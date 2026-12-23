#include "uniterm_janet.h"

#include <crt_externs.h>
#include <malloc/malloc.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

#include "janet.h"
#include "uniterm_canvas_layout.h"
#include "uniterm_line.h"
#include "uniterm_text.h"

/*
 * The allocator wrapper. janetconf.h routes every Janet allocation here. The count is the heap's
 * own size for each block, so a realloc that grows in place is still exact.
 *
 * A block that would take the count past the cap is never granted. Janet's out-of-memory path is
 * not safe to unwind, so the wrapper ends the process instead of returning null.
 */
static uint64_t live_bytes;
static uint64_t memory_cap = UNITERM_JANET_DEFAULT_MEMORY_CAP;

/* The most `live_bytes` has reached since the last reset, for cost measurements. */
static uint64_t peak_bytes;

/*
 * The failure path formats nothing and uses no stdio. The text is built when the cap is set, and
 * the default text is a literal for the default cap. The failure path only calls write.
 */
static char limit_message[160] =
    "uniterm: out of memory. A script or REPL may hold at most 1024 MiB, so uniterm ended it.\n";
static void (*limit_hook)(void *userdata);
static void *limit_hook_userdata;

void uniterm_janet_set_memory_cap(uint64_t bytes) {
    memory_cap = bytes;

    snprintf(limit_message, sizeof(limit_message),
             "uniterm: out of memory. A script or REPL may hold at most %llu MiB, so uniterm ended "
             "it.\n",
             (unsigned long long)(bytes >> 20));
}

uint64_t uniterm_janet_memory_cap(void) {
    return memory_cap;
}

void uniterm_janet_set_memory_limit_hook(void (*hook)(void *userdata), void *userdata) {
    limit_hook_userdata = userdata;
    limit_hook = hook;
}

static void memory_limit_exceeded(void) __attribute__((noreturn));

/*
 * Runs on the VM thread, inside an allocation. Stdout is not flushed, since a flush is stdio, and
 * output the script printed but not yet flushed is lost. The hook sends the notice through the
 * connection's own send, which takes the lock the watchdog's pong takes, so the two never
 * interleave. The VM thread holds no connection lock while it allocates, so taking it cannot
 * deadlock against itself.
 */
static void memory_limit_exceeded(void) {
    if (limit_hook != NULL) limit_hook(limit_hook_userdata);

    ssize_t ignored = write(STDERR_FILENO, limit_message, strlen(limit_message));

    (void)ignored;
    _exit(UNITERM_JANET_EXIT_MEMORY_LIMIT);
}

static void count_add(size_t bytes) {
    uint64_t live = __atomic_add_fetch(&live_bytes, (uint64_t)bytes, __ATOMIC_RELAXED);
    uint64_t peak = __atomic_load_n(&peak_bytes, __ATOMIC_RELAXED);

    while (live > peak && !__atomic_compare_exchange_n(&peak_bytes, &peak, live, 1,
                                                       __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
    }
}

static void count_sub(size_t bytes) {
    __atomic_fetch_sub(&live_bytes, (uint64_t)bytes, __ATOMIC_RELAXED);
}

/* Ends the process when `extra` more bytes would pass the cap. */
static void require_room(uint64_t extra) {
    uint64_t live = __atomic_load_n(&live_bytes, __ATOMIC_RELAXED);

    if (extra > memory_cap || live > memory_cap - extra) memory_limit_exceeded();
}

void *uniterm_janet_malloc(size_t size) {
    require_room((uint64_t)size);

    void *block = malloc(size);

    if (block != NULL) count_add(malloc_size(block));

    return block;
}

void *uniterm_janet_calloc(size_t count, size_t size) {
    uint64_t total = (uint64_t)count * (uint64_t)size;

    if (count != 0 && total / count != (uint64_t)size) memory_limit_exceeded();

    require_room(total);

    void *block = calloc(count, size);

    if (block != NULL) count_add(malloc_size(block));

    return block;
}

void *uniterm_janet_realloc(void *pointer, size_t size) {
    size_t old_size = pointer != NULL ? malloc_size(pointer) : 0;

    if ((uint64_t)size > (uint64_t)old_size) require_room((uint64_t)size - (uint64_t)old_size);

    void *block = realloc(pointer, size);

    if (block != NULL) {
        count_sub(old_size);
        count_add(malloc_size(block));
    }

    return block;
}

void uniterm_janet_free(void *pointer) {
    if (pointer == NULL) return;

    count_sub(malloc_size(pointer));
    free(pointer);
}

uint64_t uniterm_janet_live_bytes(void) {
    return __atomic_load_n(&live_bytes, __ATOMIC_RELAXED);
}

void uniterm_janet_reset_peak_bytes(void) {
    __atomic_store_n(&peak_bytes, __atomic_load_n(&live_bytes, __ATOMIC_RELAXED),
                     __ATOMIC_RELAXED);
}

uint64_t uniterm_janet_peak_bytes(void) {
    return __atomic_load_n(&peak_bytes, __ATOMIC_RELAXED);
}

int uniterm_janet_optimized(void) {
#ifdef __OPTIMIZE__
    return 1;
#else
    return 0;
#endif
}

const char *uniterm_janet_version(void) {
    return JANET_VERSION;
}

/*
 * No file, network, process, or FFI access, no native modules, no threads, no environment, no
 * signals, and no chroot. Janet's sandbox cannot be widened once it is applied, so a caller that
 * grants a capability clears its bit before the run.
 */
const uint32_t uniterm_janet_default_sandbox =
    JANET_SANDBOX_SANDBOX | JANET_SANDBOX_SUBPROCESS | JANET_SANDBOX_NET | JANET_SANDBOX_FFI |
    JANET_SANDBOX_FS | JANET_SANDBOX_DYNAMIC_MODULES | JANET_SANDBOX_ENV | JANET_SANDBOX_SIGNAL |
    JANET_SANDBOX_CHROOT | JANET_SANDBOX_THREADS;

typedef struct capability_name {
    const char *name;
    uint32_t flags;
} capability_name;

/* The names Janet's `sandbox` accepts, minus "all". janet.c keeps its own table private. */
static const capability_name capability_names[] = {
    {"asm", JANET_SANDBOX_ASM},
    {"chroot", JANET_SANDBOX_CHROOT},
    {"compile", JANET_SANDBOX_COMPILE},
    {"env", JANET_SANDBOX_ENV},
    {"exit", JANET_SANDBOX_EXIT},
    {"ffi", JANET_SANDBOX_FFI},
    {"ffi-define", JANET_SANDBOX_FFI_DEFINE},
    {"ffi-jit", JANET_SANDBOX_FFI_JIT},
    {"ffi-use", JANET_SANDBOX_FFI_USE},
    {"fs", JANET_SANDBOX_FS},
    {"fs-read", JANET_SANDBOX_FS_READ},
    {"fs-temp", JANET_SANDBOX_FS_TEMP},
    {"fs-write", JANET_SANDBOX_FS_WRITE},
    {"hrtime", JANET_SANDBOX_HRTIME},
    {"locale", JANET_SANDBOX_LOCALE},
    {"modules", JANET_SANDBOX_DYNAMIC_MODULES},
    {"net", JANET_SANDBOX_NET},
    {"net-connect", JANET_SANDBOX_NET_CONNECT},
    {"net-listen", JANET_SANDBOX_NET_LISTEN},
    {"sandbox", JANET_SANDBOX_SANDBOX},
    {"signal", JANET_SANDBOX_SIGNAL},
    {"subprocess", JANET_SANDBOX_SUBPROCESS},
    {"threads", JANET_SANDBOX_THREADS},
    {"unmarshal", JANET_SANDBOX_UNMARSHAL},
};

int uniterm_janet_capability_flags(const char *name, uint32_t *flags) {
    for (size_t index = 0; index < sizeof(capability_names) / sizeof(capability_names[0]);
         index++) {
        if (strcmp(capability_names[index].name, name) == 0) {
            *flags = capability_names[index].flags;

            return 0;
        }
    }

    return -1;
}

/*
 * The host is per thread, like Janet's own VM. Janet calls a host function with no way to carry a
 * pointer, so the running script's host is found here.
 */
static __thread const uniterm_host *active_host;

/*
 * What the input functions answer in the running script. The kind of run decides the words of the
 * error, since each kind of run is told what to do next.
 */
typedef enum input_run {
    INPUT_RUN_UNDECLARED = 0,
    INPUT_RUN_PACKAGE,
    INPUT_RUN_FILE_WITHOUT_INPUT,
    INPUT_RUN_FILE_WITH_INPUT
} input_run;

static __thread input_run active_input_run;
static __thread const uniterm_input *active_input;

static int32_t checked_status_level(Janet value) {
    if (janet_keyeq(value, "info")) return UNITERM_STATUS_INFO;
    if (janet_keyeq(value, "warning")) return UNITERM_STATUS_WARNING;
    if (janet_keyeq(value, "error")) return UNITERM_STATUS_ERROR;

    janet_panic("the level must be :info, :warning, or :error");
}

static Janet cfun_api_version(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);

    return janet_wrap_integer(UNITERM_JANET_API_VERSION);
}

static Janet cfun_post_status(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);

    int32_t level = checked_status_level(argv[0]);
    JanetString text = janet_getstring(argv, 1);
    int32_t length = janet_string_length(text);

    if (length > UNITERM_JANET_MAX_STATUS_BYTES) {
        janet_panicf("the text is %d bytes, and the most is %d", length,
                     UNITERM_JANET_MAX_STATUS_BYTES);
    }

    const uniterm_host *host = active_host;

    if (host == NULL || host->post_status == NULL) janet_panic("post-status is not available");

    char error[UNITERM_JANET_ERROR_CAPACITY];
    error[0] = '\0';

    int32_t status = host->post_status(host->userdata, level, text, (size_t)length, error,
                                       sizeof(error));

    error[sizeof(error) - 1] = '\0';

    if (status != 0) janet_panicf("%s", error[0] != '\0' ? error : "the host refused the call");

    return janet_wrap_nil();
}

/*
 * The input file's text and folder. A run with no input file raises, in every kind of run, so a
 * forgotten declaration never reads as an empty deck.
 */
static void require_input(const char *function) {
    if (active_input_run == INPUT_RUN_FILE_WITH_INPUT && active_input != NULL) return;

    if (active_input_run == INPUT_RUN_FILE_WITH_INPUT) {
        janet_panicf("uniterm/%s has no input file in this run", function);
    }

    if (active_input_run == INPUT_RUN_FILE_WITHOUT_INPUT) {
        janet_panicf("uniterm/%s needs the input-file permission, which this file's "
                     "(declare-permissions ...) form does not declare. Add {:kind :input-file} to "
                     "it",
                     function);
    }

    if (active_input_run == INPUT_RUN_PACKAGE) {
        janet_panicf("uniterm/%s is not available to a controller package, which cannot take an "
                     "input file. Move the code into a script file that declares {:kind "
                     ":input-file}",
                     function);
    }

    janet_panicf("uniterm/%s is available only to a declared script file. Start the file with "
                 "(declare-permissions {:kind :input-file}) and run it with uniterm run, naming "
                 "the input file first",
                 function);
}

static const char *input_kind_word(int32_t kind) {
    switch (kind) {
    case UNITERM_INPUT_PDF: return "pdf";
    case UNITERM_INPUT_FOLDER: return "folder";
    default: return "text";
    }
}

/*
 * A function that reads one kind of input. Any other kind raises, and the message names both the
 * kind this run has and what the function needs, so a script written for text only fails by name.
 */
static void require_input_kind(const char *function, int32_t wanted, const char *advice) {
    require_input(function);

    if (active_input->kind == wanted) return;

    janet_panicf("uniterm/%s needs a %s input, and this run's input file is a %s input. %s",
                 function, input_kind_word(wanted), input_kind_word(active_input->kind), advice);
}

static Janet cfun_input_text(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);
    require_input_kind("input-text", UNITERM_INPUT_TEXT,
                       "Check (uniterm/input-kind) first. A PDF's pages come from "
                       "uniterm/input-pages, and a folder's images from uniterm/input-images.");

    if (active_input->text_length == 0) return janet_cstringv("");

    return janet_wrap_string(janet_string(active_input->text, (int32_t)active_input->text_length));
}

static Janet cfun_input_kind(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);
    require_input("input-kind");

    return janet_ckeywordv(input_kind_word(active_input->kind));
}

static Janet cfun_input_name(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);
    require_input("input-name");

    return janet_cstringv(active_input->name != NULL ? active_input->name : "");
}

/* {:count n :titles {page title ...}}, with only the pages that have a title. */
static Janet cfun_input_pages(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);
    require_input_kind("input-pages", UNITERM_INPUT_PDF,
                       "Check (uniterm/input-kind) first.");

    size_t count = active_input->title_count;

    if (count > INT32_MAX / 2 || (count > 0 && (active_input->title_pages == NULL ||
                                                active_input->titles == NULL))) {
        janet_panic("uniterm/input-pages has no outline in this run");
    }

    JanetKV *titles = janet_struct_begin((int32_t)count);

    for (size_t index = 0; index < count; index++) {
        const char *title = active_input->titles[index];

        janet_struct_put(titles, janet_wrap_integer((int32_t)active_input->title_pages[index]),
                         janet_cstringv(title != NULL ? title : ""));
    }

    JanetKV *result = janet_struct_begin(2);

    janet_struct_put(result, janet_ckeywordv("count"),
                     janet_wrap_integer((int32_t)active_input->page_count));
    janet_struct_put(result, janet_ckeywordv("titles"), janet_wrap_struct(janet_struct_end(titles)));

    return janet_wrap_struct(janet_struct_end(result));
}

/* A tuple of the image names, in the order the command listed them. */
static Janet cfun_input_images(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);
    require_input_kind("input-images", UNITERM_INPUT_FOLDER,
                       "Check (uniterm/input-kind) first.");

    size_t count = active_input->image_count;

    if (count > INT32_MAX / 2 || (count > 0 && active_input->images == NULL)) {
        janet_panic("uniterm/input-images has no images in this run");
    }

    Janet *tuple = janet_tuple_begin((int32_t)count);

    for (size_t index = 0; index < count; index++) {
        const char *name = active_input->images[index];

        tuple[index] = janet_cstringv(name != NULL ? name : "");
    }

    return janet_wrap_tuple(janet_tuple_end(tuple));
}

static Janet cfun_input_folder(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);
    require_input("input-folder");

    return janet_cstringv(active_input->folder);
}

/*
 * The calls other than post-status. Each function checks its script's arguments here, writes the
 * call in the wire's encoding, and hands the bytes to the host in one callback. The reply comes
 * back as bytes, and this file turns them into Janet values, so no Swift frame ever sits between
 * a Janet error and the code that catches it.
 */

enum {
    CALL_LIST_WINDOWS = 2,
    CALL_LIST_PANES = 14,
    CALL_OPEN_PANE = 4,
    CALL_OPEN_TAB = 5,
    CALL_SEND = 6,
    CALL_SEND_COMMAND = 7,
    CALL_REQUEST_LAYOUT = 8,
    CALL_READ_CLIPBOARD = 9,
    CALL_WRITE_CLIPBOARD = 10,
    CALL_OPEN_FORM = 11,
    CALL_WAIT_FORM = 12,
    CALL_DISCARD_FORM = 13,
    CALL_FIND = 15,
    CALL_CAPTURE = 16,
    CALL_READ_CAPTURE = 17,
    CALL_DISCARD_CAPTURE = 18,
    CALL_READ_COMMAND_EVENTS = 19,
    CALL_ZOOM_PANE = 20,
    CALL_UNZOOM_PANE = 21,
    CALL_OPEN_WINDOW = 22,
    CALL_PLACE_WINDOW = 23,
    CALL_SET_MENU_BAR_ICON = 24,
    CALL_REMOVE_MENU_BAR_ICON = 25,
    CALL_SET_MENU_BAR_MENU = 26,
    CALL_ADOPT_GROUP = 27,
    CALL_OPEN_FILE = 28
};

/* The largest ID a script may hold. Every integer below it is exact in a double. */
#define MAX_ID 9007199254740991.0
#define MAX_VALUE_DEPTH 8
#define MAX_VALUE_STRING 4096
#define MAX_VALUE_BYTES (56 * 1024)
#define MAX_VALUE_KEY 32
#define MAX_VALUE_FIELDS 64
#define MAX_JSON_DEPTH 16
#define MAX_JSON_FIELDS 64
#define MAX_SCHEMA_VERSION 2147483647.0

static void put_u8(JanetBuffer *buffer, uint8_t value) {
    janet_buffer_push_u8(buffer, value);
}

static void put_u16(JanetBuffer *buffer, uint16_t value) {
    put_u8(buffer, (uint8_t)(value >> 8));
    put_u8(buffer, (uint8_t)(value & 0xFF));
}

static void put_u32(JanetBuffer *buffer, uint32_t value) {
    put_u16(buffer, (uint16_t)(value >> 16));
    put_u16(buffer, (uint16_t)(value & 0xFFFF));
}

static void put_id(JanetBuffer *buffer, uint64_t value) {
    put_u32(buffer, (uint32_t)(value >> 32));
    put_u32(buffer, (uint32_t)(value & 0xFFFFFFFF));
}

/* Strict UTF-8: no overlong forms, no surrogates, nothing above U+10FFFF. */
int uniterm_valid_utf8(const uint8_t *bytes, int32_t length) {
    int32_t index = 0;

    while (index < length) {
        uint8_t lead = bytes[index];
        int32_t extra;
        uint32_t scalar;

        if (lead < 0x80) {
            index += 1;
            continue;
        } else if (lead >= 0xC2 && lead <= 0xDF) {
            extra = 1;
            scalar = lead & 0x1F;
        } else if (lead >= 0xE0 && lead <= 0xEF) {
            extra = 2;
            scalar = lead & 0x0F;
        } else if (lead >= 0xF0 && lead <= 0xF4) {
            extra = 3;
            scalar = lead & 0x07;
        } else {
            return 0;
        }

        if (index + extra >= length) return 0;

        for (int32_t step = 1; step <= extra; step++) {
            uint8_t next = bytes[index + step];

            if ((next & 0xC0) != 0x80) return 0;

            scalar = (scalar << 6) | (next & 0x3F);
        }

        if (extra == 2 && (scalar < 0x800 || (scalar >= 0xD800 && scalar <= 0xDFFF))) return 0;
        if (extra == 3 && (scalar < 0x10000 || scalar > 0x10FFFF)) return 0;

        index += extra + 1;
    }

    return 1;
}

/*
 * An ID is an exact integer from zero to 2^53 - 1. A number that is not finite, not whole, or out
 * of that range is the script's mistake, and the message says which.
 */
static uint64_t checked_id(Janet value, const char *what) {
    if (!janet_checktype(value, JANET_NUMBER)) janet_panicf("%s must be a number", what);

    double number = janet_unwrap_number(value);

    if (isnan(number) || isinf(number)) janet_panicf("%s must be a finite number", what);
    if (number != floor(number)) janet_panicf("%s must be a whole number", what);
    if (number < 0) janet_panicf("%s must not be negative", what);
    if (number > MAX_ID) janet_panicf("%s is too large", what);

    return (uint64_t)number;
}

static void check_text(JanetString text, const char *what, int32_t limit, int forbid_slash);
static void put_text(JanetBuffer *buffer, JanetString text);

/*
 * A program names a place by an identity it was given, which is a string it never builds or reads
 * apart. The two aliases are keywords. A struct or table is the old form that named a window, a
 * pane, a tab, or the nearest pane by number or kind, which uniterm retired, so it is refused by
 * name instead of being sent.
 */
static JanetString identity_text(Janet value, const char *what) {
    if (!janet_checktype(value, JANET_STRING)) {
        janet_panicf("%s must be an identity string that a call or a find answered", what);
    }

    JanetString text = janet_unwrap_string(value);

    check_text(text, what, UNITERM_JANET_MAX_IDENTITY_TEXT_BYTES, 0);

    return text;
}

static void refuse_retired_target(void) {
    janet_panic("a struct such as {:window 1 :pane 2}, {:nearest kind}, or {:own-window true} no "
                "longer names a place. Name an identity string from an earlier answer, or from "
                "find-tabs or find-panes. The aliases are the keywords :own-tab and :own-window");
}

/*
 * A target is an identity string, :own-tab for the caller's own source tab, or :own-window for
 * the caller's own window. The app never picks a place when the call arrives, so no nearest form
 * exists. A program with no source pane of its own opens its first pane in its own window.
 */
static void put_target(JanetBuffer *buffer, Janet target) {
    if (janet_checktype(target, JANET_KEYWORD)) {
        if (janet_keyeq(target, "own-window")) {
            put_u8(buffer, 2);
        } else if (janet_keyeq(target, "own-tab")) {
            put_u8(buffer, 4);
        } else {
            janet_panic("the only aliases are :own-tab and :own-window");
        }

        return;
    }

    if (janet_checktypes(target, JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) refuse_retired_target();

    put_u8(buffer, 3);
    put_text(buffer, identity_text(target, "the place"));
}

static void check_text(JanetString text, const char *what, int32_t limit, int forbid_slash) {
    int32_t length = janet_string_length(text);

    if (length == 0) janet_panicf("%s must not be empty", what);

    if (length > limit) janet_panicf("%s is %d bytes, and the most is %d", what, length, limit);

    if (memchr(text, 0, (size_t)length) != NULL) janet_panicf("%s must not hold a NUL byte", what);

    if (forbid_slash && memchr(text, '/', (size_t)length) != NULL) {
        janet_panicf("%s must be a name, not a path", what);
    }

    if (!uniterm_valid_utf8(text, length)) janet_panicf("%s is not UTF-8", what);
}

static void put_text(JanetBuffer *buffer, JanetString text) {
    put_u16(buffer, (uint16_t)janet_string_length(text));
    janet_buffer_push_bytes(buffer, text, janet_string_length(text));
}

/* A directory must be an absolute path. A relative one would resolve against the helper's own. */
static JanetString checked_directory(Janet value) {
    if (!janet_checktype(value, JANET_STRING)) janet_panic("the :directory must be a string");

    JanetString text = janet_unwrap_string(value);

    check_text(text, "the :directory", UNITERM_JANET_MAX_DIRECTORY_BYTES, 0);

    if (text[0] != '/') {
        janet_panic("the :directory must be an absolute path, because the script's own "
                    "directory is never used");
    }

    return text;
}

static void put_optional_directory(JanetBuffer *buffer, Janet value) {
    if (janet_checktype(value, JANET_NIL)) {
        put_u8(buffer, 0);

        return;
    }

    put_u8(buffer, 1);
    put_text(buffer, checked_directory(value));
}

/*
 * Options follow the positional arguments as keyword and value pairs. A nil value stands for an
 * option left out. An unknown or repeated option is the script's mistake.
 */
typedef struct call_options {
    Janet axis;
    Janet directory;
    Janet control;
} call_options;

/* A call that splits takes :axis and :control too. Every call that opens takes :directory. */
static call_options parse_options(int32_t argc, Janet *argv, int32_t first, int allow_axis) {
    call_options options = {janet_wrap_nil(), janet_wrap_nil(), janet_wrap_nil()};
    int seen_axis = 0;
    int seen_directory = 0;
    int seen_control = 0;

    if ((argc - first) % 2 != 0) janet_panic("each option needs a value, as in :directory \"/tmp\"");

    for (int32_t index = first; index < argc; index += 2) {
        if (allow_axis && janet_keyeq(argv[index], "axis")) {
            if (seen_axis++) janet_panic("the :axis is given twice");

            options.axis = argv[index + 1];
        } else if (allow_axis && janet_keyeq(argv[index], "control")) {
            if (seen_control++) janet_panic("the :control is given twice");

            options.control = argv[index + 1];
        } else if (janet_keyeq(argv[index], "directory")) {
            if (seen_directory++) janet_panic("the :directory is given twice");

            options.directory = argv[index + 1];
        } else {
            janet_panic(allow_axis ? "the options are :axis, :control, and :directory"
                                   : "the only option is :directory");
        }
    }

    return options;
}

/* Reads one value from a reply and moves past it. Returns 0 when the bytes are not a value. */
static int skip_value(const uint8_t **cursor, const uint8_t *end, int depth) {
    if (depth > MAX_VALUE_DEPTH || *cursor >= end) return 0;

    uint8_t tag = *(*cursor)++;

    switch (tag) {
    case 0:
    case 1:
    case 2:
        return 1;

    case 3: {
        if (end - *cursor < 8) return 0;

        uint64_t value = 0;

        for (int step = 0; step < 8; step++) value = (value << 8) | *(*cursor)++;

        return value <= (uint64_t)MAX_ID;
    }

    case 7: {
        if (end - *cursor < 8) return 0;

        uint64_t bits = 0;

        for (int step = 0; step < 8; step++) bits = (bits << 8) | *(*cursor)++;

        double number;

        memcpy(&number, &bits, sizeof(number));

        return isfinite(number);
    }

    case 4: {
        if (end - *cursor < 4) return 0;

        uint32_t length = 0;

        for (int step = 0; step < 4; step++) length = (length << 8) | *(*cursor)++;

        if (length > MAX_VALUE_STRING || (size_t)(end - *cursor) < length) return 0;
        if (!uniterm_valid_utf8(*cursor, (int32_t)length)) return 0;

        *cursor += length;

        return 1;
    }

    case 8: {
        if (end - *cursor < 4) return 0;

        uint32_t length = 0;

        for (int step = 0; step < 4; step++) length = (length << 8) | *(*cursor)++;

        if (length > MAX_VALUE_BYTES || (size_t)(end - *cursor) < length) return 0;

        *cursor += length;

        return 1;
    }

    case 5: {
        if (end - *cursor < 2) return 0;

        uint32_t count = ((uint32_t)(*cursor)[0] << 8) | (*cursor)[1];

        *cursor += 2;

        for (uint32_t index = 0; index < count; index++) {
            if (!skip_value(cursor, end, depth + 1)) return 0;
        }

        return 1;
    }

    case 6: {
        if (end - *cursor < 2) return 0;

        uint32_t count = ((uint32_t)(*cursor)[0] << 8) | (*cursor)[1];

        *cursor += 2;

        if (count > MAX_VALUE_FIELDS) return 0;

        const uint8_t *keys[MAX_VALUE_FIELDS];
        uint8_t key_lengths[MAX_VALUE_FIELDS];

        for (uint32_t index = 0; index < count; index++) {
            if (*cursor >= end) return 0;

            uint8_t length = *(*cursor)++;

            if (length == 0 || length > MAX_VALUE_KEY || end - *cursor < length) return 0;

            for (uint8_t step = 0; step < length; step++) {
                if ((*cursor)[step] <= 0x20 || (*cursor)[step] >= 0x7F) return 0;
            }

            for (uint32_t earlier = 0; earlier < index; earlier++) {
                if (key_lengths[earlier] == length && memcmp(keys[earlier], *cursor, length) == 0) {
                    return 0;
                }
            }

            keys[index] = *cursor;
            key_lengths[index] = length;
            *cursor += length;

            if (!skip_value(cursor, end, depth + 1)) return 0;
        }

        return 1;
    }

    default:
        return 0;
    }
}

/* Builds a Janet value from bytes that skip_value accepted, so it never has to refuse any. */
static Janet decode_value(const uint8_t **cursor) {
    uint8_t tag = *(*cursor)++;

    switch (tag) {
    case 1:
        return janet_wrap_false();

    case 2:
        return janet_wrap_true();

    case 3: {
        uint64_t value = 0;

        for (int step = 0; step < 8; step++) value = (value << 8) | *(*cursor)++;

        return janet_wrap_number((double)value);
    }

    case 7: {
        uint64_t bits = 0;

        for (int step = 0; step < 8; step++) bits = (bits << 8) | *(*cursor)++;

        double number;

        memcpy(&number, &bits, sizeof(number));

        return janet_wrap_number(number);
    }

    case 4: {
        uint32_t length = 0;

        for (int step = 0; step < 4; step++) length = (length << 8) | *(*cursor)++;

        Janet text = janet_wrap_string(janet_string(*cursor, (int32_t)length));

        *cursor += length;

        return text;
    }

    case 8: {
        uint32_t length = 0;

        for (int step = 0; step < 4; step++) length = (length << 8) | *(*cursor)++;

        Janet bytes = janet_wrap_string(janet_string(*cursor, (int32_t)length));

        *cursor += length;

        return bytes;
    }

    case 5: {
        uint32_t count = ((uint32_t)(*cursor)[0] << 8) | (*cursor)[1];

        *cursor += 2;

        JanetArray *array = janet_array((int32_t)count);

        for (uint32_t index = 0; index < count; index++) {
            janet_array_push(array, decode_value(cursor));
        }

        return janet_wrap_array(array);
    }

    case 6: {
        uint32_t count = ((uint32_t)(*cursor)[0] << 8) | (*cursor)[1];

        *cursor += 2;

        JanetKV *record = janet_struct_begin((int32_t)count);

        for (uint32_t index = 0; index < count; index++) {
            uint8_t length = *(*cursor)++;
            Janet key = janet_wrap_keyword(janet_keyword(*cursor, length));

            *cursor += length;

            janet_struct_put(record, key, decode_value(cursor));
        }

        return janet_wrap_struct(janet_struct_end(record));
    }

    default:
        return janet_wrap_nil();
    }
}

/* The keyword a failure kind from the app goes by in a structured error. */
static const char *failure_kind_name(int32_t status) {
    switch (status - UNITERM_JANET_APP_FAILURE_BASE) {
    case 1: return "bad-argument";
    case 2: return "refused";
    case 4: return "not-found";
    case 5: return "unsupported";
    case 6: return "reply-lost";
    case 7: return "busy";
    case 8: return "ended";
    case 9: return "rate-limited";
    default: return "failed";
    }
}

/* Raises a struct of :kind and :message, which a script can tell apart without reading words. */
static void panic_failure(const char *kind, const char *text) {
    JanetKV *record = janet_struct_begin(2);

    janet_struct_put(record, janet_ckeywordv("kind"), janet_ckeywordv(kind));
    janet_struct_put(record, janet_ckeywordv("message"), janet_cstringv(text));
    janet_panicv(janet_wrap_struct(janet_struct_end(record)));
}

/* Set when the host cut a wait short because of an interrupt. The shim's ask reads and clears it. */
static int call_interrupted;

/*
 * Runs one call through the host and turns its reply into a Janet value. A failure raises the
 * app's text. With `structured`, it raises a struct of :kind and :message instead, so a script
 * can tell a refusal from its own mistake without reading the words. With `raw`, the reply is not
 * a value: its first byte is 1 when text follows and 0 when there is none, and the text is
 * returned as a string of any length the frame holds.
 */
static Janet invoke_reply_inner(JanetBuffer *request, int structured, int raw) {
    const uniterm_host *host = active_host;

    if (host == NULL || host->call == NULL) janet_panic("this function is not available");

    char error[UNITERM_JANET_ERROR_CAPACITY];
    uint8_t *reply = NULL;
    size_t reply_length = 0;

    error[0] = '\0';

    int32_t status = host->call(host->userdata, request->data, (size_t)request->count, &reply,
                                &reply_length, error, sizeof(error));

    error[sizeof(error) - 1] = '\0';

    if (status == UNITERM_JANET_CALL_INTERRUPTED) {
        free(reply);
        call_interrupted = 1;

        return janet_wrap_nil();
    }

    if (status != 0) {
        free(reply);

        const char *text = error[0] != '\0' ? error : "the host refused the call";

        if (structured) panic_failure(failure_kind_name(status), text);

        janet_panicf("%s", text);
    }

    if (raw) {
        int readable = reply != NULL && reply_length > 0 && reply[0] <= 1
                       && (reply[0] == 1 || reply_length == 1)
                       && uniterm_valid_utf8(reply + 1, (int32_t)(reply_length - 1));

        if (!readable) {
            free(reply);
            janet_panic("uniterm sent a reply that could not be read");
        }

        Janet text = reply[0] == 1 ? janet_stringv(reply + 1, (int32_t)(reply_length - 1))
                                   : janet_wrap_nil();

        free(reply);

        return text;
    }

    if (reply == NULL || reply_length == 0) {
        free(reply);

        return janet_wrap_nil();
    }

    const uint8_t *cursor = reply;
    const uint8_t *end = reply + reply_length;
    int readable = skip_value(&cursor, end, 0) && cursor == end;

    if (!readable) {
        free(reply);
        janet_panic("uniterm sent a reply that could not be read");
    }

    cursor = reply;

    Janet value = decode_value(&cursor);

    free(reply);

    return value;
}

/*
 * Result handles a browser helper owns until it hands the value back. A helper that makes a handle
 * and waits on it registers the handle here. When an interrupt cuts the form short, the shim sends
 * the discard the helper's own cleanup would have, since Janet pauses an interrupted fiber and runs
 * no cleanup. A handle the script holds by name from an earlier form is never here, because each form
 * starts with the table empty.
 */
#define MAX_GUARDS 8

typedef struct guarded_handle {
    Janet tab;
    Janet handle;
} guarded_handle;

static guarded_handle guards[MAX_GUARDS];
static int guard_count;

static void guard_reset(void) {
    for (int index = 0; index < guard_count; index++) {
        janet_gcunroot(guards[index].tab);
        janet_gcunroot(guards[index].handle);
    }

    guard_count = 0;
}

static void release_guards_if_interrupted(void);

static Janet invoke_reply(JanetBuffer *request, int structured, int raw) {
    if (guard_count == 0) return invoke_reply_inner(request, structured, raw);

    JanetTryState state;
    Janet result = janet_wrap_nil();

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        result = invoke_reply_inner(request, structured, raw);
        janet_restore(&state);
    } else {
        Janet failure = state.payload;

        janet_restore(&state);
        release_guards_if_interrupted();
        janet_panicv(failure);
    }

    release_guards_if_interrupted();

    return result;
}

static Janet invoke_call(JanetBuffer *request, int structured) {
    return invoke_reply(request, structured, 0);
}

static Janet invoke(JanetBuffer *request) {
    return invoke_call(request, 0);
}

static Janet cfun_list_windows(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);

    JanetBuffer *request = janet_buffer(8);

    put_u16(request, CALL_LIST_WINDOWS);

    return invoke(request);
}

static Janet cfun_list_panes(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    JanetBuffer *request = janet_buffer(16);

    put_u16(request, CALL_LIST_PANES);

    if (janet_checktypes(argv[0], JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) refuse_retired_target();

    put_text(request, identity_text(argv[0], "the window"));

    return invoke(request);
}

/*
 * A find query is a struct or table with the optional keys :applet, :owner, :title, and :order.
 * The applet is a keyword such as :browser. The owner is :me, :other, or :user. The title is text
 * that a title must hold. The order is :first, the default, :last, or :nearest, which measures
 * from the caller's own pane. The app checks what the query means, and returns identities the
 * program names in its later calls.
 */
static Janet find_call(int32_t argc, Janet *argv, uint8_t subject) {
    janet_arity(argc, 0, 1);

    Janet query = argc > 0 ? argv[0] : janet_wrap_nil();

    if (!janet_checktype(query, JANET_NIL) &&
        !janet_checktypes(query, JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) {
        janet_panic("the query must be a struct or a table such as "
                    "{:applet :browser :owner :me :order :nearest}");
    }

    Janet applet = janet_wrap_nil();
    Janet owner = janet_wrap_nil();
    Janet title = janet_wrap_nil();
    Janet order = janet_wrap_nil();

    if (!janet_checktype(query, JANET_NIL)) {
        const JanetKV *entries;
        int32_t capacity;

        if (janet_checktype(query, JANET_STRUCT)) {
            entries = janet_unwrap_struct(query);
            capacity = janet_struct_capacity(entries);
        } else {
            JanetTable *table = janet_unwrap_table(query);

            entries = table->data;
            capacity = table->capacity;
        }

        for (int32_t index = 0; index < capacity; index++) {
            if (janet_checktype(entries[index].key, JANET_NIL)) continue;

            Janet key = entries[index].key;
            Janet value = entries[index].value;

            if (janet_keyeq(key, "applet")) {
                applet = value;
            } else if (janet_keyeq(key, "owner")) {
                owner = value;
            } else if (janet_keyeq(key, "title")) {
                title = value;
            } else if (janet_keyeq(key, "order")) {
                order = value;
            } else if (janet_keyeq(key, "mine")) {
                janet_panic("the :mine key is retired. Write :owner :me");
            } else if (janet_keyeq(key, "nearest")) {
                janet_panic("the :nearest key is retired. Write :order :nearest");
            } else if (janet_keyeq(key, "last")) {
                janet_panic("the :last key is retired. Write :order :last");
            } else {
                janet_panic("the query keys are :applet, :owner, :title, and :order");
            }
        }
    }

    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_FIND);
    put_u8(request, subject);

    if (janet_checktype(applet, JANET_NIL)) {
        put_u8(request, 0);
    } else {
        if (!janet_checktype(applet, JANET_KEYWORD)) {
            janet_panic("the :applet must be a keyword such as :browser");
        }

        JanetString kind = janet_unwrap_keyword(applet);

        check_text(kind, "the :applet", UNITERM_JANET_MAX_KIND_BYTES, 1);
        put_u8(request, 1);
        put_text(request, kind);
    }

    if (janet_checktype(owner, JANET_NIL)) {
        put_u8(request, 0);
    } else if (janet_keyeq(owner, "me")) {
        put_u8(request, 1);
    } else if (janet_keyeq(owner, "other")) {
        put_u8(request, 2);
    } else if (janet_keyeq(owner, "user")) {
        put_u8(request, 3);
    } else {
        janet_panic("the :owner must be :me, :other, or :user");
    }

    if (janet_checktype(title, JANET_NIL)) {
        put_u8(request, 0);
    } else {
        if (!janet_checktype(title, JANET_STRING)) janet_panic("the :title must be a string");

        JanetString text = janet_unwrap_string(title);

        check_text(text, "the :title", UNITERM_JANET_MAX_FIND_TITLE_BYTES, 0);
        put_u8(request, 1);
        put_text(request, text);
    }

    if (janet_checktype(order, JANET_NIL) || janet_keyeq(order, "first")) {
        put_u8(request, 1);
    } else if (janet_keyeq(order, "last")) {
        put_u8(request, 2);
    } else if (janet_keyeq(order, "nearest")) {
        put_u8(request, 3);
    } else {
        janet_panic("the :order must be :first, :last, or :nearest");
    }

    return invoke(request);
}

static Janet cfun_find_tabs(int32_t argc, Janet *argv) {
    return find_call(argc, argv, 1);
}

static Janet cfun_find_panes(int32_t argc, Janet *argv) {
    return find_call(argc, argv, 2);
}

static Janet cfun_open_pane(int32_t argc, Janet *argv) {
    janet_arity(argc, 2, -1);

    if (!janet_checktype(argv[0], JANET_KEYWORD)) {
        janet_panic("the applet kind must be a keyword such as :terminal");
    }

    JanetString kind = janet_unwrap_keyword(argv[0]);

    check_text(kind, "the applet kind", UNITERM_JANET_MAX_KIND_BYTES, 1);

    call_options options = parse_options(argc, argv, 2, 1);
    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_OPEN_PANE);
    put_text(request, kind);
    put_target(request, argv[1]);

    if (janet_checktype(options.axis, JANET_NIL)) {
        put_u8(request, 0);
    } else if (janet_keyeq(options.axis, "row")) {
        put_u8(request, 1);
    } else if (janet_keyeq(options.axis, "column")) {
        put_u8(request, 2);
    } else {
        janet_panic("the :axis must be :row or :column");
    }

    put_optional_directory(request, options.directory);

    if (janet_checktype(options.control, JANET_NIL) || janet_keyeq(options.control, "disconnected")) {
        put_u8(request, 0);
    } else if (janet_keyeq(options.control, "remote-controlled")) {
        put_u8(request, 1);
    } else {
        janet_panic("the :control must be :disconnected or :remote-controlled");
    }

    return invoke_call(request, 1);
}

static Janet cfun_open_tab(int32_t argc, Janet *argv) {
    janet_arity(argc, 1, -1);

    call_options options = parse_options(argc, argv, 1, 0);
    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_OPEN_TAB);
    put_target(request, argv[0]);
    put_optional_directory(request, options.directory);

    return invoke_call(request, 1);
}

/*
 * Opens one file the way the user's open routes it.
 *
 * The path is absolute, since a relative one would resolve against the helper's own directory.
 *
 * The only option is :pane, an identity string. An alias names no pane a file lands in, so it is
 * refused here.
 *
 * Leaving :pane out asks for a new pane beside the script's own.
 */
static Janet cfun_open_file(int32_t argc, Janet *argv) {
    janet_arity(argc, 1, 3);

    if (!janet_checktype(argv[0], JANET_STRING)) janet_panic("the path must be a string");

    JanetString path = janet_unwrap_string(argv[0]);

    check_text(path, "the path", UNITERM_JANET_MAX_DIRECTORY_BYTES, 0);

    if (path[0] != '/') {
        janet_panic("the path must be an absolute path, because the script's own directory is "
                    "never used");
    }

    Janet pane = janet_wrap_nil();

    if (argc > 1) {
        if (argc != 3) janet_panic("each option needs a value, as in :pane \"p:...\"");

        if (!janet_keyeq(argv[1], "pane")) janet_panic("the only option is :pane");

        pane = argv[2];

        if (janet_checktype(pane, JANET_KEYWORD)) {
            janet_panic("the :pane must be a pane identity, and takes no alias. Leave it out to "
                        "open a new pane beside the script's own");
        }

        if (janet_checktypes(pane, JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) refuse_retired_target();
    }

    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_OPEN_FILE);
    put_text(request, path);

    if (janet_checktype(pane, JANET_NIL)) {
        put_u8(request, 0);
    } else {
        put_u8(request, 1);
        put_u8(request, 3);
        put_text(request, identity_text(pane, "the :pane"));
    }

    return invoke_call(request, 1);
}

static Janet pane_zoom_call(int32_t argc, Janet *argv, uint16_t code) {
    janet_fixarity(argc, 1);

    JanetBuffer *request = janet_buffer(64);

    put_u16(request, code);
    put_target(request, argv[0]);

    return invoke(request);
}

static Janet cfun_zoom_pane(int32_t argc, Janet *argv) {
    return pane_zoom_call(argc, argv, CALL_ZOOM_PANE);
}

static Janet cfun_unzoom_pane(int32_t argc, Janet *argv) {
    return pane_zoom_call(argc, argv, CALL_UNZOOM_PANE);
}

static Janet cfun_send(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 3);

    if (!janet_checktype(argv[1], JANET_STRING)) janet_panic("the file name must be a string");

    JanetString name = janet_unwrap_string(argv[1]);

    check_text(name, "the file name", UNITERM_JANET_MAX_FILE_NAME_BYTES, 1);

    if (name[0] == '.') janet_panic("the file name must not start with a dot");

    const uint8_t *bytes = NULL;
    int32_t length = 0;

    if (janet_checktype(argv[2], JANET_STRING)) {
        bytes = janet_unwrap_string(argv[2]);
        length = janet_string_length(bytes);
    } else if (janet_checktype(argv[2], JANET_BUFFER)) {
        JanetBuffer *content = janet_unwrap_buffer(argv[2]);

        bytes = content->data;
        length = content->count;
    } else {
        janet_panic("the content must be a string or a buffer");
    }

    if (length > UNITERM_JANET_MAX_SEND_BYTES) {
        janet_panicf("the content is %d bytes, and the most is %d", length,
                     UNITERM_JANET_MAX_SEND_BYTES);
    }

    JanetBuffer *request = janet_buffer(length + 64);

    put_u16(request, CALL_SEND);
    put_target(request, argv[0]);
    put_text(request, name);
    janet_buffer_push_bytes(request, bytes, length);

    return invoke(request);
}

/* Names what the JSON writer writes, such as "the arguments", in its errors, and holds its limit. */
typedef struct json_context {
    const char *what;
    int32_t limit;

    /* Raises a too-large error as a struct of :kind and :message, as the call's own failures are. */
    int structured;
} json_context;

static void json_text(JanetBuffer *out, const uint8_t *text, int32_t length,
                      const json_context *context) {
    if (!uniterm_valid_utf8(text, length)) janet_panicf("a string in %s is not UTF-8", context->what);

    janet_buffer_push_u8(out, '"');

    for (int32_t index = 0; index < length; index++) {
        uint8_t byte = text[index];

        if (byte == '"' || byte == '\\') {
            janet_buffer_push_u8(out, '\\');
            janet_buffer_push_u8(out, byte);
        } else if (byte == '\n' || byte == '\r' || byte == '\t') {
            janet_buffer_push_u8(out, '\\');
            janet_buffer_push_u8(out, byte == '\n' ? 'n' : byte == '\r' ? 'r' : 't');
        } else if (byte < 0x20) {
            char escaped[8];

            snprintf(escaped, sizeof(escaped), "\\u%04x", byte);
            janet_buffer_push_cstring(out, escaped);
        } else {
            janet_buffer_push_u8(out, byte);
        }
    }

    janet_buffer_push_u8(out, '"');
}

static void json_too_large(const json_context *context) {
    if (context->structured) {
        char message[128];

        snprintf(message, sizeof(message), "%s would be more than %d bytes as JSON", context->what,
                 context->limit);
        panic_failure("bad-argument", message);
    }

    janet_panicf("%s would be more than %d bytes as JSON", context->what, context->limit);
}

/*
 * Writes a Janet value as JSON, for an applet command's arguments or a layout. A struct or table
 * becomes an object whose keys are keywords or strings, an array or tuple becomes an array, and a
 * keyword value becomes a string. Anything else, a number that is not finite, text that is not
 * UTF-8, a repeated key, or a value past the bounds is the script's mistake, and nothing is sent.
 */
static void json_value(JanetBuffer *out, Janet value, int depth, const json_context *context) {
    if (depth > MAX_JSON_DEPTH) janet_panicf("too many levels of nesting in %s", context->what);

    if (out->count > context->limit) json_too_large(context);

    switch (janet_type(value)) {
    case JANET_NIL:
        janet_buffer_push_cstring(out, "null");
        return;

    case JANET_BOOLEAN:
        janet_buffer_push_cstring(out, janet_unwrap_boolean(value) ? "true" : "false");
        return;

    case JANET_NUMBER: {
        double number = janet_unwrap_number(value);
        char text[40];

        if (!isfinite(number)) janet_panicf("a number in %s is not finite", context->what);

        if (number == floor(number) && fabs(number) <= MAX_ID) {
            snprintf(text, sizeof(text), "%.0f", number);
        } else {
            snprintf(text, sizeof(text), "%.17g", number);
        }

        janet_buffer_push_cstring(out, text);
        return;
    }

    case JANET_STRING:
    case JANET_KEYWORD:
    case JANET_SYMBOL: {
        const uint8_t *text = janet_unwrap_string(value);

        json_text(out, text, janet_string_length(text), context);
        return;
    }

    case JANET_BUFFER: {
        JanetBuffer *buffer = janet_unwrap_buffer(value);

        json_text(out, buffer->data, buffer->count, context);
        return;
    }

    case JANET_ARRAY:
    case JANET_TUPLE: {
        const Janet *items = NULL;
        int32_t count = 0;

        janet_indexed_view(value, &items, &count);
        janet_buffer_push_u8(out, '[');

        for (int32_t index = 0; index < count; index++) {
            if (index > 0) janet_buffer_push_u8(out, ',');

            json_value(out, items[index], depth + 1, context);
        }

        janet_buffer_push_u8(out, ']');
        return;
    }

    case JANET_STRUCT:
    case JANET_TABLE: {
        const JanetKV *entries = NULL;
        int32_t count = 0;
        int32_t capacity = 0;
        const uint8_t *keys[MAX_JSON_FIELDS];
        int32_t key_lengths[MAX_JSON_FIELDS];
        int32_t written = 0;

        janet_dictionary_view(value, &entries, &count, &capacity);

        if (count > MAX_JSON_FIELDS) {
            janet_panicf("an object in %s has more than %d fields", context->what, MAX_JSON_FIELDS);
        }

        janet_buffer_push_u8(out, '{');

        for (const JanetKV *entry = janet_dictionary_next(entries, capacity, NULL); entry != NULL;
             entry = janet_dictionary_next(entries, capacity, entry)) {
            if (!janet_checktypes(entry->key, JANET_TFLAG_KEYWORD | JANET_TFLAG_STRING)) {
                janet_panicf("a key in %s must be a keyword or a string", context->what);
            }

            const uint8_t *key = janet_unwrap_string(entry->key);
            int32_t length = janet_string_length(key);

            for (int32_t earlier = 0; earlier < written; earlier++) {
                if (key_lengths[earlier] == length && memcmp(keys[earlier], key, (size_t)length) == 0) {
                    janet_panicf("a key in %s is given twice", context->what);
                }
            }

            keys[written] = key;
            key_lengths[written] = length;

            if (written > 0) janet_buffer_push_u8(out, ',');

            written++;
            json_text(out, key, length, context);
            janet_buffer_push_u8(out, ':');
            json_value(out, entry->value, depth + 1, context);
        }

        janet_buffer_push_u8(out, '}');
        return;
    }

    default:
        janet_panicf("%s cannot hold a %T", context->what, value);
    }
}

/* Writes a struct or table as one JSON object, within the context's limit. */
static JanetBuffer *json_object(Janet value, const json_context *context) {
    JanetBuffer *json = janet_buffer(64);

    json_value(json, value, 0, context);

    if (json->count > context->limit) json_too_large(context);

    return json;
}

/* One part of a schema version: a whole number from 0 to the wire's largest. */
static uint32_t schema_part(Janet value, const char *what) {
    if (!janet_checktype(value, JANET_NUMBER)) {
        janet_panicf("the schema version %s must be a number", what);
    }

    double part = janet_unwrap_number(value);

    if (!isfinite(part) || part != floor(part) || part < 0 || part > MAX_SCHEMA_VERSION) {
        janet_panicf("the schema version %s must be a whole number that is not negative", what);
    }

    return (uint32_t)part;
}

/*
 * Reads a schema version: a [major minor] tuple or array, or a bare whole number n, which means
 * [n 0]. Anything else is the script's mistake, and nothing is sent.
 */
static void schema_version(Janet value, uint32_t *major, uint32_t *minor) {
    if (janet_checktypes(value, JANET_TFLAG_TUPLE | JANET_TFLAG_ARRAY)) {
        const Janet *parts;
        int32_t count;

        if (!janet_indexed_view(value, &parts, &count) || count != 2) {
            janet_panic("the schema version must be a [major minor] tuple");
        }

        *major = schema_part(parts[0], "major");
        *minor = schema_part(parts[1], "minor");

        return;
    }

    if (!janet_checktype(value, JANET_NUMBER)) {
        janet_panic("the schema version must be a number or a [major minor] tuple");
    }

    *major = schema_part(value, "number");
    *minor = 0;
}

static Janet cfun_send_command(int32_t argc, Janet *argv) {
    janet_arity(argc, 4, 5);

    if (!janet_checktype(argv[1], JANET_KEYWORD)) {
        janet_panic("the applet type must be a keyword such as :fixture-slides");
    }

    JanetString type = janet_unwrap_keyword(argv[1]);

    check_text(type, "the applet type", UNITERM_JANET_MAX_KIND_BYTES, 1);

    uint32_t major;
    uint32_t minor;

    schema_version(argv[2], &major, &minor);

    if (!janet_checktypes(argv[3], JANET_TFLAG_KEYWORD | JANET_TFLAG_STRING)) {
        janet_panic("the command must be a keyword or a string such as :show-slide");
    }

    JanetString command = janet_unwrap_string(argv[3]);

    check_text(command, "the command", UNITERM_JANET_MAX_COMMAND_NAME_BYTES, 1);

    Janet arguments = argc > 4 ? argv[4] : janet_wrap_nil();
    json_context context = {"the arguments", UNITERM_JANET_MAX_COMMAND_ARGUMENT_BYTES, 1};
    JanetBuffer *json;

    if (janet_checktype(arguments, JANET_NIL)) {
        json = janet_buffer(4);
        janet_buffer_push_cstring(json, "{}");
    } else if (janet_checktypes(arguments, JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) {
        json = json_object(arguments, &context);
    } else {
        janet_panic("the arguments must be a struct or a table");
    }

    JanetBuffer *request = janet_buffer(json->count + 128);

    put_u16(request, CALL_SEND_COMMAND);
    put_target(request, argv[0]);
    put_text(request, type);
    put_u32(request, major);
    put_u32(request, minor);
    put_text(request, command);
    put_u32(request, (uint32_t)json->count);
    janet_buffer_push_bytes(request, json->data, json->count);

    return invoke_call(request, 1);
}

/*
 * A layout is a struct or table the app reads as JSON: {:split :row :children [...]} for a split,
 * {:pane-id id} for a pane already open, and {:open kind ...} for a new one. The shim checks only
 * that it is data it can write. The app checks its meaning, since the app trusts no helper.
 */
static Janet cfun_request_layout(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);

    if (!janet_checktypes(argv[1], JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) {
        janet_panic("the layout must be a struct or a table such as {:split :row :children [...]}");
    }

    json_context context = {"the layout", UNITERM_JANET_MAX_LAYOUT_BYTES, 1};
    JanetBuffer *json = json_object(argv[1], &context);
    JanetBuffer *request = janet_buffer(json->count + 64);

    put_u16(request, CALL_REQUEST_LAYOUT);
    put_target(request, argv[0]);
    put_u32(request, (uint32_t)json->count);
    janet_buffer_push_bytes(request, json->data, json->count);

    return invoke_call(request, 1);
}

static Janet cfun_open_window(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    if (!janet_checktypes(argv[0], JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) {
        janet_panic("the layout must be a struct or table");
    }

    json_context context = {"the layout", UNITERM_JANET_MAX_LAYOUT_BYTES, 1};
    JanetBuffer *json = json_object(argv[0], &context);
    JanetBuffer *request = janet_buffer(json->count + 8);

    put_u16(request, CALL_OPEN_WINDOW);
    put_u32(request, (uint32_t)json->count);
    janet_buffer_push_bytes(request, json->data, json->count);

    return invoke_call(request, 1);
}

static Janet cfun_place_window(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);

    JanetBuffer *request = janet_buffer(8);
    put_u16(request, CALL_PLACE_WINDOW);

    return invoke_call(request, 1);
}

/*
 * The icon is a struct of :symbol, an SF Symbol name, and an optional :tint, a keyword. The app
 * checks that the symbol exists and that the tint is one of its named colors.
 */
static Janet cfun_set_menu_bar_icon(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    if (!janet_checktypes(argv[0], JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) {
        janet_panic("the icon must be a struct such as {:symbol \"hammer\" :tint :red}");
    }

    Janet symbol = janet_get(argv[0], janet_ckeywordv("symbol"));
    Janet tint = janet_get(argv[0], janet_ckeywordv("tint"));

    if (!janet_checktype(symbol, JANET_STRING)) janet_panic("the :symbol must be a string");

    JanetString symbol_text = janet_unwrap_string(symbol);

    check_text(symbol_text, "the :symbol", UNITERM_JANET_MAX_MENU_BAR_SYMBOL_BYTES, 0);

    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_SET_MENU_BAR_ICON);
    put_text(request, symbol_text);

    if (janet_checktype(tint, JANET_NIL)) {
        put_u8(request, 0);
    } else if (janet_checktype(tint, JANET_KEYWORD)) {
        JanetString tint_text = janet_unwrap_keyword(tint);

        check_text(tint_text, "the :tint", UNITERM_JANET_MAX_MENU_BAR_SYMBOL_BYTES, 1);
        put_u8(request, 1);
        put_text(request, tint_text);
    } else {
        janet_panic("the :tint must be a keyword such as :red");
    }

    return invoke_call(request, 1);
}

/* The JSON writer spells a keyword as a string, so a script's :41 would come back as "41". An
 * entry's value is the script's own string and the app returns it unchanged, so the shim refuses
 * any other type before it is written. */
static void check_menu_bar_string(Janet holder, const char *key, const char *what) {
    if (!janet_checktypes(holder, JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) return;

    Janet value = janet_get(holder, janet_ckeywordv(key));

    if (!janet_checktype(value, JANET_NIL) && !janet_checktype(value, JANET_STRING)) {
        janet_panicf("%s must be a string", what);
    }
}

/*
 * The drop-down is a tuple or array of elements. Each element is a struct whose kind comes from its
 * key, or the keyword :separator. The app checks every rule that does not depend on a Janet type.
 */
static Janet cfun_set_menu_bar_menu(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    const Janet *elements;
    int32_t count;

    if (!janet_indexed_view(argv[0], &elements, &count)) {
        janet_panic("the menu must be a tuple or array of elements");
    }

    for (int32_t index = 0; index < count; index++) {
        Janet element = elements[index];

        check_menu_bar_string(element, "value", "an element's :value");
        check_menu_bar_string(element, "selected", "a group's :selected");

        if (!janet_checktypes(element, JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) continue;

        const Janet *entries;
        int32_t entry_count;

        if (janet_indexed_view(janet_get(element, janet_ckeywordv("entries")), &entries,
                               &entry_count)) {
            for (int32_t entry = 0; entry < entry_count; entry++) {
                check_menu_bar_string(entries[entry], "value", "an entry's :value");
            }
        }
    }

    json_context context = {"the menu", UNITERM_JANET_MAX_MENU_BAR_MENU_BYTES, 1};
    JanetBuffer *json = json_object(argv[0], &context);
    JanetBuffer *request = janet_buffer(json->count + 8);

    put_u16(request, CALL_SET_MENU_BAR_MENU);
    put_u32(request, (uint32_t)json->count);
    janet_buffer_push_bytes(request, json->data, json->count);

    return invoke_call(request, 1);
}

static Janet cfun_adopt_group(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);

    JanetBuffer *request = janet_buffer(8);

    put_u16(request, CALL_ADOPT_GROUP);

    return invoke_call(request, 1);
}

static Janet cfun_remove_menu_bar_icon(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);

    JanetBuffer *request = janet_buffer(8);

    put_u16(request, CALL_REMOVE_MENU_BAR_ICON);

    return invoke_call(request, 1);
}

static Janet cfun_read_clipboard(int32_t argc, Janet *argv) {
    (void)argv;
    janet_fixarity(argc, 0);

    JanetBuffer *request = janet_buffer(8);

    put_u16(request, CALL_READ_CLIPBOARD);

    return invoke_reply(request, 1, 1);
}

/* The text may be empty. A longer text is refused rather than cut, so the clipboard never holds
 * a part of what the script meant. */
static Janet cfun_write_clipboard(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    JanetString text = janet_getstring(argv, 0);
    int32_t length = janet_string_length(text);

    if (length > UNITERM_JANET_MAX_CLIPBOARD_BYTES) {
        janet_panicf("the text is %d bytes, and the most is %d", length,
                     UNITERM_JANET_MAX_CLIPBOARD_BYTES);
    }

    if (!uniterm_valid_utf8(text, length)) janet_panic("the text is not UTF-8");

    JanetBuffer *request = janet_buffer(length + 8);

    put_u16(request, CALL_WRITE_CLIPBOARD);
    put_text(request, text);

    return invoke_call(request, 1);
}

/*
 * The spec is JSON text. The app reads it strictly and checks every field, so the shim checks only
 * that the text fits the wire and is UTF-8. A script that builds a spec as a struct writes the
 * text first.
 */
static Janet cfun_open_form(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    JanetString spec = janet_getstring(argv, 0);
    int32_t length = janet_string_length(spec);

    if (length > UNITERM_JANET_MAX_FORM_BYTES) {
        janet_panicf("the form spec is %d bytes, and the most is %d", length,
                     UNITERM_JANET_MAX_FORM_BYTES);
    }

    if (!uniterm_valid_utf8(spec, length)) janet_panic("the form spec is not UTF-8");

    JanetBuffer *request = janet_buffer(length + 16);

    put_u16(request, CALL_OPEN_FORM);
    put_u32(request, (uint32_t)length);
    janet_buffer_push_bytes(request, spec, length);

    return invoke_call(request, 1);
}

static Janet cfun_wait_form(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    JanetBuffer *request = janet_buffer(16);

    put_u16(request, CALL_WAIT_FORM);
    put_id(request, checked_id(argv[0], "the form"));

    return invoke_call(request, 1);
}

static Janet cfun_discard_form(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    JanetBuffer *request = janet_buffer(16);

    put_u16(request, CALL_DISCARD_FORM);
    put_id(request, checked_id(argv[0], "the form"));

    return invoke_call(request, 1);
}

/*
 * Reads the events of the commands this run declared. The cursor is nil, to ask for the newest
 * position, or the one a reply gave. The timeout is a whole number of milliseconds, at most the
 * longest wait. The app checks the rest, since the cursor means something only to the run's own
 * buffer.
 */
static Janet cfun_read_command_events(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);

    JanetBuffer *request = janet_buffer(32);
    uint64_t timeout = checked_id(argv[1], "the timeout");

    if (timeout > UNITERM_JANET_MAX_COMMAND_WAIT_MS) {
        janet_panicf("the timeout is at most %d milliseconds", UNITERM_JANET_MAX_COMMAND_WAIT_MS);
    }

    put_u16(request, CALL_READ_COMMAND_EVENTS);

    if (janet_checktype(argv[0], JANET_NIL)) {
        put_u8(request, 0);
        put_id(request, 0);
    } else {
        put_u8(request, 1);
        put_id(request, checked_id(argv[0], "the cursor"));
    }

    put_u32(request, (uint32_t)timeout);

    return invoke_call(request, 1);
}

/*
 * A capture takes a place and one option, :of, which is :tab, the default, :pane, or :full-page. The
 * app checks which place each one needs. The reply is held until the image is ready, so the call
 * returns a struct with the handle the image is read under.
 */
static Janet cfun_capture(int32_t argc, Janet *argv) {
    janet_arity(argc, 1, 3);

    uint8_t of = 1;

    if (argc == 3) {
        if (!janet_keyeq(argv[1], "of")) janet_panic("the only option is :of");

        if (janet_keyeq(argv[2], "tab")) {
            of = 1;
        } else if (janet_keyeq(argv[2], "pane")) {
            of = 2;
        } else if (janet_keyeq(argv[2], "full-page")) {
            of = 3;
        } else {
            janet_panic("the :of must be :tab, :pane, or :full-page");
        }
    } else if (argc == 2) {
        janet_panic("each option needs a value, as in :of :pane");
    }

    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_CAPTURE);
    put_u8(request, of);
    put_target(request, argv[0]);

    return invoke_call(request, 1);
}

static JanetString capture_handle(Janet value) {
    if (!janet_checktype(value, JANET_STRING)) janet_panic("the handle must be a string");

    JanetString handle = janet_unwrap_string(value);

    check_text(handle, "the handle", UNITERM_JANET_MAX_RESULT_HANDLE_BYTES, 1);

    return handle;
}

static Janet cfun_read_capture(int32_t argc, Janet *argv) {
    janet_arity(argc, 1, 2);

    JanetString handle = capture_handle(argv[0]);
    uint64_t offset = argc > 1 ? checked_id(argv[1], "the offset") : 0;
    JanetBuffer *request = janet_buffer(64);

    put_u16(request, CALL_READ_CAPTURE);
    put_text(request, handle);
    put_id(request, offset);

    return invoke_call(request, 1);
}

static Janet cfun_discard_capture(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    JanetBuffer *request = janet_buffer(48);

    put_u16(request, CALL_DISCARD_CAPTURE);
    put_text(request, capture_handle(argv[0]));

    return invoke_call(request, 1);
}

/*
 * Asking a form from a struct.
 *
 * The converter writes the struct as the spec's JSON, and checks the spelling Janet scripts use
 * for it. Keys are keywords, and so are the ids and the closed words, `:type`, `:block`, `:level`,
 * `:role`, and `:mode`. Text, string defaults, and a choice's value, label, and detail are strings.
 * A string where a keyword belongs, or a keyword where a string belongs, is refused before anything
 * is sent. The one place keys are strings is a table block's `:rows`, whose keys are text the user
 * reads.
 *
 * The app reads the JSON strictly and checks every field, so the converter checks only spelling.
 */

typedef enum form_scope { FORM_PLAIN, FORM_ROWS } form_scope;

static void form_refuse(const char *format, ...) __attribute__((noreturn, format(printf, 1, 2)));

/* Raises a struct of :kind :bad-argument and the formatted :message, as the app's refusal of a spec does. */
static void form_refuse(const char *format, ...) {
    char message[UNITERM_JANET_ERROR_CAPACITY];
    va_list arguments;

    va_start(arguments, format);
    vsnprintf(message, sizeof(message), format, arguments);
    va_end(arguments);
    panic_failure("bad-argument", message);
    abort();
}

typedef struct form_word {
    const char *key;
    const char *example;
} form_word;

/* The keys whose values are keywords, each with an example for the message. */
static const form_word form_words[] = {{"id", ":region"},   {"type", ":string"},
                                       {"block", ":paragraph"}, {"level", ":warning"},
                                       {"role", ":primary"}, {"mode", ":open"}};

static const form_word *form_word_for(const uint8_t *key, int32_t length) {
    for (size_t index = 0; index < sizeof(form_words) / sizeof(form_words[0]); index++) {
        const char *name = form_words[index].key;

        if ((size_t)length == strlen(name) && memcmp(key, name, (size_t)length) == 0) {
            return &form_words[index];
        }
    }

    return NULL;
}

/*
 * The shortest decimal that reads back as the same double, so `0.1` is written as 0.1 and not as
 * 0.10000000000000001. A whole number below 10^15 is written with no exponent.
 */
static void format_shortest(char *text, size_t size, double number) {
    if (number == 0) number = 0;

    if (number == floor(number) && fabs(number) < 1e15) {
        snprintf(text, size, "%.0f", number);

        return;
    }

    for (int precision = 1; precision <= 17; precision++) {
        snprintf(text, size, "%.*g", precision, number);

        if (strtod(text, NULL) == number) return;
    }
}

static void form_value(JanetBuffer *out, Janet value, int depth, const char *field,
                       form_scope scope, const json_context *context);

static void form_object(JanetBuffer *out, Janet value, int depth, form_scope scope,
                        const json_context *context) {
    const JanetKV *entries = NULL;
    int32_t count = 0;
    int32_t capacity = 0;
    int32_t written = 0;

    janet_dictionary_view(value, &entries, &count, &capacity);
    janet_buffer_push_u8(out, '{');

    for (const JanetKV *entry = janet_dictionary_next(entries, capacity, NULL); entry != NULL;
         entry = janet_dictionary_next(entries, capacity, entry)) {
        int wants_string = scope == FORM_ROWS;

        if (janet_checktype(entry->key, wants_string ? JANET_STRING : JANET_KEYWORD) == 0) {
            if (wants_string) {
                form_refuse("a key in a table block's :rows must be a string, since it is text "
                            "the user reads");
            }

            if (janet_checktype(entry->key, JANET_STRING)) {
                form_refuse("the key \"%s\" in the form must be a keyword, such as :text",
                            (const char *)janet_unwrap_string(entry->key));
            }

            form_refuse("a key in the form must be a keyword, such as :text");
        }

        const uint8_t *key = janet_unwrap_string(entry->key);
        int32_t length = janet_string_length(key);

        if (written > 0) janet_buffer_push_u8(out, ',');

        written++;
        json_text(out, key, length, context);
        janet_buffer_push_u8(out, ':');

        char name[64];

        snprintf(name, sizeof(name), "the :%.*s", length > 40 ? 40 : length, (const char *)key);

        const form_word *word = scope == FORM_PLAIN ? form_word_for(key, length) : NULL;

        if (word != NULL) {
            if (!janet_checktype(entry->value, JANET_KEYWORD)) {
                form_refuse("%s must be a keyword, such as %s", name, word->example);
            }

            const uint8_t *text = janet_unwrap_keyword(entry->value);

            json_text(out, text, janet_string_length(text), context);

            continue;
        }

        if (scope == FORM_ROWS && !janet_checktype(entry->value, JANET_STRING)) {
            form_refuse("a value in a table block's :rows must be a string");
        }

        int is_rows = scope == FORM_PLAIN && length == 4 && memcmp(key, "rows", 4) == 0;

        form_value(out, entry->value, depth + 1, name, is_rows ? FORM_ROWS : FORM_PLAIN, context);
    }

    janet_buffer_push_u8(out, '}');
}

static void form_value(JanetBuffer *out, Janet value, int depth, const char *field,
                       form_scope scope, const json_context *context) {
    if (depth > MAX_JSON_DEPTH) form_refuse("the form nests more than %d levels", MAX_JSON_DEPTH);

    if (out->count > context->limit) json_too_large(context);

    switch (janet_type(value)) {
    case JANET_NIL:
        janet_buffer_push_cstring(out, "null");
        return;

    case JANET_BOOLEAN:
        janet_buffer_push_cstring(out, janet_unwrap_boolean(value) ? "true" : "false");
        return;

    case JANET_NUMBER: {
        double number = janet_unwrap_number(value);
        char text[40];

        if (!isfinite(number)) form_refuse("%s must be a finite number", field);

        format_shortest(text, sizeof(text), number);
        janet_buffer_push_cstring(out, text);
        return;
    }

    case JANET_STRING: {
        const uint8_t *text = janet_unwrap_string(value);

        json_text(out, text, janet_string_length(text), context);
        return;
    }

    case JANET_BUFFER: {
        JanetBuffer *buffer = janet_unwrap_buffer(value);

        json_text(out, buffer->data, buffer->count, context);
        return;
    }

    case JANET_KEYWORD:
        form_refuse("%s must be a string, since only ids and the words :type, :block, :level, "
                    ":role, and :mode are keywords",
                    field);

    case JANET_ARRAY:
    case JANET_TUPLE: {
        const Janet *items = NULL;
        int32_t count = 0;

        janet_indexed_view(value, &items, &count);
        janet_buffer_push_u8(out, '[');

        for (int32_t index = 0; index < count; index++) {
            if (index > 0) janet_buffer_push_u8(out, ',');

            form_value(out, items[index], depth + 1, field, FORM_PLAIN, context);
        }

        janet_buffer_push_u8(out, ']');
        return;
    }

    case JANET_STRUCT:
    case JANET_TABLE:
        form_object(out, value, depth, scope, context);
        return;

    default:
        form_refuse("%s cannot hold a %s", field, janet_type_names[janet_type(value)]);
    }
}

static JanetBuffer *form_json(Janet spec) {
    json_context context = {"the form spec", UNITERM_JANET_MAX_FORM_BYTES, 1};
    JanetBuffer *json = janet_buffer(256);

    form_value(json, spec, 0, "the form", FORM_PLAIN, &context);

    if (json->count > context.limit) json_too_large(&context);

    return json;
}

/* Spells the result's `:action` and `:outcome` as keywords, as the spec spells an id. */
static Janet form_result(Janet decoded) {
    if (!janet_checktype(decoded, JANET_STRUCT)) return decoded;

    const JanetKV *entries = janet_unwrap_struct(decoded);
    int32_t count = janet_struct_length(entries);
    int32_t capacity = janet_struct_capacity(entries);
    JanetKV *copy = janet_struct_begin(count);

    for (const JanetKV *entry = janet_dictionary_next(entries, capacity, NULL); entry != NULL;
         entry = janet_dictionary_next(entries, capacity, entry)) {
        Janet value = entry->value;

        if ((janet_keyeq(entry->key, "action") || janet_keyeq(entry->key, "outcome"))
            && janet_checktype(value, JANET_STRING)) {
            JanetString text = janet_unwrap_string(value);

            value = janet_wrap_keyword(janet_keyword(text, janet_string_length(text)));
        }

        janet_struct_put(copy, entry->key, value);
    }

    return janet_wrap_struct(janet_struct_end(copy));
}

/*
 * Frees a form's handle after the form is done or the wait failed. A failure here, such as a
 * handle the app already freed, changes nothing the script needs, so it is dropped.
 */
static void discard_form_quietly(uint64_t handle) {
    JanetTryState state;

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        JanetBuffer *request = janet_buffer(16);

        put_u16(request, CALL_DISCARD_FORM);
        put_id(request, handle);
        invoke_call(request, 1);
    }

    janet_restore(&state);
}

/*
 * Opens a form, waits for the user, and returns the result as a struct. The handle is discarded on
 * every way out. An error from the wait is discarded under and raised again as it was. A wait that
 * an interrupt cut short was discarded by the host's own call, so the function returns nil and the
 * interrupt stops the script.
 */
static Janet cfun_ask(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    if (!janet_checktypes(argv[0], JANET_TFLAG_STRUCT | JANET_TFLAG_TABLE)) {
        form_refuse("the form must be a struct or a table such as {:items [...]}");
    }

    JanetBuffer *json = form_json(argv[0]);
    JanetBuffer *request = janet_buffer(json->count + 16);

    put_u16(request, CALL_OPEN_FORM);
    put_u32(request, (uint32_t)json->count);
    janet_buffer_push_bytes(request, json->data, json->count);

    Janet opened = invoke_call(request, 1);

    if (!janet_checktype(opened, JANET_STRUCT)) form_refuse("the app did not answer with a form");

    Janet form = janet_struct_get(janet_unwrap_struct(opened), janet_ckeywordv("form"));
    uint64_t handle = checked_id(form, "the form");
    JanetTryState state;
    Janet result = janet_wrap_nil();

    call_interrupted = 0;

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        JanetBuffer *wait = janet_buffer(16);

        put_u16(wait, CALL_WAIT_FORM);
        put_id(wait, handle);
        result = invoke_call(wait, 1);
        janet_restore(&state);
    } else {
        Janet failure = state.payload;

        janet_restore(&state);
        discard_form_quietly(handle);
        janet_panicv(failure);
    }

    if (call_interrupted) {
        call_interrupted = 0;

        return janet_wrap_nil();
    }

    discard_form_quietly(handle);

    return form_result(result);
}


/* Sends the discard for one guarded handle, and swallows a failure, since the form is stopping. */
static void send_guard_discard(Janet tab, Janet handle) {
    JanetTryState state;

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        json_context context = {"the handle", 256, 1};
        JanetBuffer *json = janet_buffer(48);

        janet_buffer_push_cstring(json, "{\"handle\":");
        json_value(json, handle, 0, &context);
        janet_buffer_push_u8(json, '}');

        JanetBuffer *request = janet_buffer(json->count + 128);

        put_u16(request, CALL_SEND_COMMAND);
        put_target(request, tab);
        put_text(request, janet_cstring("browser"));
        put_u32(request, 0);
        put_u32(request, 0);
        put_text(request, janet_cstring("discard-result"));
        put_u32(request, (uint32_t)json->count);
        janet_buffer_push_bytes(request, json->data, json->count);
        invoke_call(request, 1);
    }

    janet_restore(&state);
}

/* After a call, frees every guarded handle when an interrupt is waiting or cut the call short. */
static void release_guards_if_interrupted(void) {
    if (guard_count == 0) return;
    if (!call_interrupted && !uniterm_janet_interrupt_pending()) return;

    guarded_handle held[MAX_GUARDS];
    int count = guard_count;

    memcpy(held, guards, sizeof(held[0]) * (size_t)count);
    guard_count = 0;

    for (int index = 0; index < count; index++) send_guard_discard(held[index].tab, held[index].handle);

    for (int index = 0; index < count; index++) {
        janet_gcunroot(held[index].tab);
        janet_gcunroot(held[index].handle);
    }
}

static Janet cfun_guard_handle(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 2);

    if (!janet_checktypes(argv[1], JANET_TFLAG_STRING)) janet_panic("the handle must be a string");
    if (guard_count >= MAX_GUARDS) janet_panic("too many handles are guarded at once");

    janet_gcroot(argv[0]);
    janet_gcroot(argv[1]);
    guards[guard_count].tab = argv[0];
    guards[guard_count].handle = argv[1];
    guard_count++;

    return janet_wrap_nil();
}

static Janet cfun_unguard_handle(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    for (int index = 0; index < guard_count; index++) {
        if (!janet_equals(guards[index].handle, argv[0])) continue;

        janet_gcunroot(guards[index].tab);
        janet_gcunroot(guards[index].handle);

        for (int next = index; next + 1 < guard_count; next++) guards[next] = guards[next + 1];

        guard_count--;
        break;
    }

    return janet_wrap_nil();
}

static const JanetReg browser_internal_cfuns[] = {
    {"guard-handle", cfun_guard_handle, "(guard-handle tab handle)\n\nFor the browser helpers."},
    {"unguard-handle", cfun_unguard_handle, "(unguard-handle handle)\n\nFor the browser helpers."},
    {NULL, NULL, NULL}};

/*
 * The bytes a value takes as JSON, written as `send-command` writes the arguments. The canvas
 * helpers pack shapes into commands under the argument bound with it, so the count must match the
 * bridge's own writer byte for byte. A value the writer refuses raises its error.
 */
static Janet cfun_json_size(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    json_context context = {"the shape", 16 * 1024 * 1024, 0};
    JanetBuffer *json = janet_buffer(256);

    json_value(json, argv[0], 0, &context);

    if (json->count > context.limit) json_too_large(&context);

    return janet_wrap_number((double)json->count);
}

static const JanetReg canvas_internal_cfuns[] = {
    {"json-size", cfun_json_size, "(json-size value)\n\nFor the canvas helpers."},
    {NULL, NULL, NULL}};

static const JanetReg uniterm_cfuns[] = {
    {"api-version", cfun_api_version,
     "(uniterm/api-version)\n\nThe version of the host API. It stays 0 until uniterm's "
     "maintainers declare it version 1. A change that breaks a script lands in place."},
    {"post-status", cfun_post_status,
     "(uniterm/post-status level text)\n\nPosts a message to the status bar. The level is "
     ":info, :warning, or :error."},
    {"input-text", cfun_input_text,
     "(uniterm/input-text)\n\nReturns the text of the input file, which uniterm read with your "
     "own access before the script ran. A file declares {:kind :input-file} to take one, and the "
     "input file is the first argument after the script's file. A PDF or a folder input gets an "
     "error that names its kind. Any other run gets an error."},
    {"input-folder", cfun_input_folder,
     "(uniterm/input-folder)\n\nReturns the folder the input file is in, as an absolute path "
     "with every link resolved, or the input folder itself for a folder input. It is the folder "
     "the text viewer may show images and PDF pages from, once you approve the run. Any run with "
     "no input file gets an error."},
    {"input-kind", cfun_input_kind,
     "(uniterm/input-kind)\n\nReturns :text, :pdf, or :folder. A name ending in .pdf in any "
     "letter case is a PDF, a folder is a folder, and any other file is text. The kind follows "
     "the file's canonical name, so a link named deck.pdf to a file named otherwise is text. Any "
     "run with no input file gets an error."},
    {"input-name", cfun_input_name,
     "(uniterm/input-name)\n\nReturns the canonical base name of the input file or folder, with "
     "every link resolved and no directory part. Name a file inside input-folder by it. Any run "
     "with no input file gets an error."},
    {"input-pages", cfun_input_pages,
     "(uniterm/input-pages)\n\nReturns {:count n :titles {page title ...}} for a PDF input. The "
     "count is the number of pages. The titles hold the first outline title of each page that has "
     "one, by page number from 1. A title is untrusted text, at most 240 bytes. A PDF of more "
     "than 5000 pages ends the run before the script starts. Any other input gets an error."},
    {"input-images", cfun_input_images,
     "(uniterm/input-images)\n\nReturns a tuple of the image names of a folder input, in natural "
     "name order. A name that is not UTF-8 or holds a control character, a name that starts with "
     "a dot, and anything that is not a regular file inside the folder is left out. A folder of "
     "more than 5000 images ends the run before the script starts. Any other input gets an "
     "error."},
    {"list-windows", cfun_list_windows,
     "(uniterm/list-windows)\n\nReturns the script's own window, then the window the script "
     "opened, as an array. The own window is {:window-id id :pane-id id :control mode}, with "
     ":title, :key, and :zoom when its pane is remote-controlled. The opened window is "
     "{:window-id id :opened true}, with :title and :zoom under the same rule. A :zoom is there "
     "only while a pane of that window is zoomed. It is {:window-id id :pane-id id :origin "
     "origin}, where the origin is user, this-run, or another-controller. A script outside any "
     "pane gets an error."},
    {"list-panes", cfun_list_panes,
     "(uniterm/list-panes window-id)\n\nReturns the panes the script may control in its own "
     "window, or in the window it opened, as an array of structs with :window-id, :pane-id, "
     ":applet, :control, :owner, :title, :focused, :tabs, and :held-directory when the applet "
     "reports one. The held directory is the path as the applet holds it. It may be gone, "
     "unreachable, or from another machine whose shell reported localhost, so check it before "
     "relying on it. Each tab is a struct of :window-id, :pane-id, :tab-id, :title, :owner, and "
     ":selected. Returns nil for any other window."},
    {"find-tabs", cfun_find_tabs,
     "(uniterm/find-tabs &opt query)\n\nReturns the tabs the script may act on, as an array of "
     "structs with :window-id, :pane-id, :tab-id, :applet, :title, :owner, and :selected. The "
     "query is a struct with the optional keys :applet, a keyword such as :browser, :owner, one "
     "of :me, :other, or :user, :title, text that a title holds, and :order, one of :first, "
     ":last, or :nearest. :nearest measures from the script's own pane. The identities name the "
     "same tab until it closes."},
    {"find-panes", cfun_find_panes,
     "(uniterm/find-panes &opt query)\n\nReturns the panes the script may open a tab in, open "
     "a pane beside, or lay out from, as an array of structs with :window-id, :pane-id, :applet, "
     ":title, :owner, and :control. A pane is listed once, however many tabs it holds. The query "
     "is the one find-tabs takes."},
    {"open-pane", cfun_open_pane,
     "(uniterm/open-pane kind pane &named axis control directory)\n\nSplits a pane the script "
     "may control and starts an applet in the new one, in the script's group. The kind is "
     ":terminal, :data-viewer, :map-viewer, :image-viewer, :text-viewer, :browser, :canvas, or "
     ":file-explorer. "
     "The pane is a pane identity, or :own-window for a program that runs in no uniterm tab, "
     "which opens beside its own newest pane. The axis is :row or :column. The control is "
     ":disconnected, the default, or :remote-controlled. The directory is an absolute path, and "
     "defaults to the one the pane reports. Returns {:window-id id :pane-id id :tab-id id} for "
     "the new pane and its first tab. A failure raises a struct of :kind and :message, and "
     "nothing changes. The kind is :rate-limited when the script is out of opening turns."},
    {"zoom-pane", cfun_zoom_pane,
     "(uniterm/zoom-pane pane)\n\nZooms a remote-controlled member of this run. "
     "Returns :outcome as zoomed, already-zoomed, or not-a-member. The zoomed and "
     "already-zoomed results include a :zoom record with the pane identity and origin. A failure "
     "raises :rate-limited when the script is out of tab selection turns."},
    {"unzoom-pane", cfun_unzoom_pane,
     "(uniterm/unzoom-pane pane)\n\nEnds a zoom on a remote-controlled member of this run. "
     "Returns :outcome as unzoomed, not-zoomed, or not-a-member. A failure raises :rate-limited "
     "when the script is out of tab selection turns."},
    {"open-tab", cfun_open_tab,
     "(uniterm/open-tab pane &named directory)\n\nOpens a tab in a pane that has tabs and "
     "returns {:window-id id :pane-id id :tab-id id}. The pane is a pane identity. The directory "
     "is an absolute path, and defaults to the one the pane reports. A failure raises a struct of "
     ":kind and :message, and nothing changes. The kind is :rate-limited when the script is out "
     "of opening turns."},
    {"open-file", cfun_open_file,
     "(uniterm/open-file path &named pane)\n\nOpens a file the way your own open routes it, and "
     "returns {:outcome opened :window-id id :pane-id id :tab-id id}, with :new-pane true when it "
     "made a pane. The path is absolute and must lie inside a directory the script's path-read "
     "power holds. With :pane, a pane identity, the file opens as a tab in that pane, which must "
     "be the applet that opens the file. With no :pane, it opens in a new pane beside the "
     "script's own, only for an applet that never takes a file in place, such as the terminal for "
     "a folder. That needs pane-control, and a pane that loads a page also needs "
     "browser-navigation. A tab file that lists more than 15 tabs asks you in a sheet first. "
     "When you cancel, it returns {:outcome cancelled}, which is an answer, not a failure. A "
     "failure raises a struct of :kind and :message, and adds no tab or pane. The kind is "
     ":not-found when no pane the script may address opens the file, and when the open needs a "
     "new pane and the script lacks pane-control. It is :refused for a missing path-read or "
     "browser-navigation power, which the message names, and :rate-limited when the script is "
     "out of opening turns. A sheet spends the open's turn as it shows, and a cancel or a later "
     "failure keeps it spent."},
    {"send", cfun_send,
     "(uniterm/send place name content)\n\nSends content to a viewer pane. The name is a file "
     "name such as \"report.csv\", and its extension picks how the viewer reads the content. "
     "The pane of a terminal refuses it. The place is a tab identity, or a pane identity for a "
     "pane whose applet has one tab. Returns {:window-id id :pane-id id :tab-id id} for what it "
     "filled."},
    {"send-command", cfun_send_command,
     "(uniterm/send-command place applet-type schema-version command &opt arguments)\n\nSends "
     "one command to the applet of a pane the script may control, and returns the applet's reply. "
     "The place is a tab identity, or :own-tab, for an applet with tabs, and a pane identity for "
     "an applet with one tab. The applet type and the command schema version are the ones the "
     "script was written for. "
     "The version is a [major minor] tuple, or a whole number n, which means [n 0]. The applet "
     "takes its own major and any minor up to its own, and refuses the rest. The command is a "
     "keyword or a string, and the arguments a struct or a table. A failure raises a struct of "
     ":kind and :message, where :kind is :bad-argument, :refused, :not-found, :unsupported, or "
     ":failed, or :reply-lost when the command ran and its reply could not reach the script. "
     "A command past its budget fails as :rate-limited, and nothing runs. "
     "The budget refills over time, so the script may try again later. A "
     "place that is not open and a place the script may not reach fail the same way."},
    {"open-window", cfun_open_window,
     "(uniterm/open-window layout)\n\nOpens one window on the primary display, holding the new "
     "panes the layout names, and returns {:outcome outcome :window-id id :panes [...]}, with one "
     "struct of :window-id, :pane-id, and :tab-id for each pane. The outcome is full-screen or "
     "shared-spaces. With mirrored-displays, one-display, or no-audience-display as the outcome, "
     "nothing opens and the reply holds only :outcome. A run opens one window, and a second call "
     "is refused even after the user closes the first. A failure raises a struct of :kind and "
     ":message, where :kind is :rate-limited when the script is out of opening turns."},
    {"place-window", cfun_place_window,
     "(uniterm/place-window)\n\nMoves the script's own window to the audience display, and "
     "returns {:outcome outcome}. The outcome is full-screen, when the window also enters full "
     "screen, or shared-spaces. With mirrored-displays, one-display, or no-audience-display as "
     "the outcome, the window stays where it is. A failure raises a struct of :kind and "
     ":message, and says when the window moved before it failed. The kind is :rate-limited when "
     "the script is out of opening turns."},
    {"set-menu-bar-icon", cfun_set_menu_bar_icon,
     "(uniterm/set-menu-bar-icon {:symbol name :tint color})\n\nPuts the script's icon in the "
     "macOS menu bar, or changes it, and returns {:outcome outcome}. The :symbol is an SF Symbol "
     "name. The :tint is :red, :orange, :yellow, :green, :blue, or :purple, and an omitted :tint "
     "means none. An untinted icon follows the menu bar's own color. The outcome is shown when "
     "the icon changed at once, or held when the script is out of turns and the change waits for "
     "the next refill, which then applies the newest state. A symbol the running macOS lacks, a "
     "tint that is not named, and a script past its icon caps are refused, and the icon stays as "
     "it was. The script needs the :menu-bar permission. The icon leaves when the run ends or "
     "loses its grant."},
    {"set-menu-bar-menu", cfun_set_menu_bar_menu,
     "(uniterm/set-menu-bar-menu elements)\n\nReplaces the script's whole part of its menu bar "
     "drop-down, and returns {:outcome replaced}. The elements are a tuple or array, each one "
     "a struct whose kind is its key, or :separator. {:title text :value text} is the script's "
     "title with a value beside it, and at most one is allowed. {:status text} is a grey line "
     "and {:heading text} a section heading. {:action :name} is a clickable row for a command "
     "the file declared under :menu-bar. {:choices :name :selected value :entries [...]} is a "
     "pick-one group and {:list :name :entries [...]} a list. An entry is {:title text :value "
     "string}, and may carry a :symbol, an SF Symbol name. A group's :selected and every :value "
     "are strings. Choosing an action records its command's event. Choosing an entry records it "
     "with the entry's value. A group's checkmark moves only when the next call selects the "
     "entry. A struct with two kind keys, another bare keyword, a command the file did not "
     "declare, a symbol the running macOS lacks, a second title, text or a value past its "
     "bound, and more than the row cap are refused, and the drop-down stays as it was. The call "
     "spends no turns. The script needs the :menu-bar permission. The drop-down goes when the "
     "run ends or loses its grant."},
    {"adopt-group", cfun_adopt_group,
     "(uniterm/adopt-group)\n\nAsks to take back the group an earlier run of this script left "
     "on the pane the script runs in, after a relaunch. Returns {:outcome outcome}. The outcome is "
     "none-waiting when no restored group on the script's own pane belongs to it, cannot-adopt "
     "when one does and cannot be adopted as it stands, denied-earlier when the user already "
     "denied that group, and otherwise the user's answer: allowed, denied, or withdrawn. An "
     "allowed reply also holds :members, one struct of :pane-id, :window-id, :applet, :title, and :mode for "
     "each pane the script now owns. Place them with a later request-layout that names each one "
     "by :pane-id. The call waits for the user, who answers in Pending Requests. A script that "
     "did not declare (declare-permissions ...) with pane-control, a script whose own pane is "
     "disconnected, a script that already owns a group at its pane, and a request made while "
     "another waits are refused or busy, and nothing changes."},
    {"remove-menu-bar-icon", cfun_remove_menu_bar_icon,
     "(uniterm/remove-menu-bar-icon)\n\nTakes the script's menu bar icon down at once, and "
     "cancels a change that was waiting for a turn. It returns {:outcome outcome}, removed or "
     "none."},
    {"request-layout", cfun_request_layout,
     "(uniterm/request-layout pane-id layout)\n\nLays out the script's own subtree, starting "
     "from a pane the script may control, and returns {:window-id id :panes [...]} with one "
     "struct of :window-id, :pane-id, and :tab-id for each leaf of the layout, in order. A "
     "split is {:split :row or :column :children [...]}, an open pane is {:pane-id id}, and a new pane is "
     "{:open kind} with :control, :directory, and :exec "
     "{:argv [...] :directory path :environment-keys [...]} as options. Any node may take "
     ":weight. The first layout holds the starting pane and new panes, and wraps them in a group "
     "the script owns. A later one from the same pane places every pane of that group once. A "
     "driver a layout declares runs only once the user chooses Run. A failure raises a struct of "
     ":kind and :message, and nothing changes. The kind is :busy while another layout from the "
     "script is still being prepared, or :rate-limited when the script is out of opening turns."},
    {"read-clipboard", cfun_read_clipboard,
     "(uniterm/read-clipboard)\n\nReturns the clipboard's plain text, or nil when it holds none. "
     "Reading is a permission of its own, apart from writing and from pane control. The user "
     "approves it in uniterm, and the call waits until the user answers. A failure raises a struct "
     "of :kind and :message, where :kind is :refused when the user denied it or the script may not "
     "ask, :busy while too many of the script's requests wait, or :failed."},
    {"write-clipboard", cfun_write_clipboard,
     "(uniterm/write-clipboard text)\n\nReplaces the clipboard with plain text, at most 32 KiB. "
     "Writing is a permission of its own, apart from reading and from pane control. The user "
     "approves it in uniterm, and the call waits until the user answers. A failure raises a struct "
     "of :kind and :message, as uniterm/read-clipboard does, and leaves the clipboard as it was."},
    {"open-form", cfun_open_form,
     "(uniterm/open-form spec)\n\nShows a form to the user and returns {:form handle :window-id "
     "id :pane-id id :tab-id id} at once. The "
     "spec is the form's JSON text, at most 32 KiB, which uniterm reads strictly. Asking is a "
     "permission of its own, :ask-user, which gives no pane control. A failure raises a struct of "
     ":kind and :message, where :kind is :bad-argument for a spec uniterm refuses, :busy while "
     "this program or this window holds as many forms as it may, :refused, or :failed."},
    {"wait-form", cfun_wait_form,
     "(uniterm/wait-form form)\n\nWaits for the user to finish a form and returns the result as a "
     "struct. Reading does not consume the result, so it may be read again until the handle is "
     "discarded. The wait has no deadline. A failure raises a struct of :kind and :message, where "
     ":kind is :ended when the form ended before the user answered it, or :not-found for a handle "
     "that is not open."},
    {"read-command-events", cfun_read_command_events,
     "(uniterm/read-command-events cursor timeout)\n\nReads the events of the commands this "
     "script declared, and returns {:events [...] :cursor n :dropped n :commands [...]}. The cursor "
     "is nil, which answers at once with the newest position and no events, or the :cursor of an "
     "earlier reply. The timeout is the most milliseconds to wait for an event, from 0 to 30000. "
     "Each event is {:name \"next-slide\" :pane id :input \"palette\"}, and :commands holds "
     "the names the script declared. The read only looks, so a reply that is lost loses nothing. "
     ":dropped counts the events the buffer of 256 dropped before the ones returned. A cursor past "
     "the newest event, or from before this run, raises :bad-argument. A failure raises a struct "
     "of :kind and :message, where :kind is :ended when the run ended, was revoked, or lost its "
     "power to declare commands. Most scripts use uniterm/command-events and "
     "uniterm/next-command instead."},
    {"discard-form", cfun_discard_form,
     "(uniterm/discard-form form)\n\nFrees a form's handle. A form still open closes as ended, "
     "and a wait on it fails as :ended."},
    {"capture", cfun_capture,
     "(uniterm/capture place &named of)\n\nTakes an image of a tab or a pane as a PNG, and returns "
     "{:handle h :size bytes :clamped bool :scale pixels-per-point} once it is ready. The :of is "
     ":tab, the default, :pane, or :full-page. A tab or full-page capture names a tab identity, or "
     ":own-tab for the tab the script runs in, and shows that tab's content alone. A pane capture "
     "names a pane identity, and shows the whole pane with its tab bar. The image may show only "
     "tabs the script opened and the tab it runs in, and only files it may read. The call waits "
     "until the image is ready, at most ten seconds. Capturing needs the pane-capture permission, "
     "and the pane's remote control. A failure raises a struct of :kind and :message, where the "
     "message begins with the reason, such as outside-tab-scope. Read the PNG with "
     "uniterm/read-capture, and free it with uniterm/discard-capture."},
    {"read-capture", cfun_read_capture,
     "(uniterm/read-capture handle &opt offset)\n\nReads one chunk of a capture's PNG, from a byte "
     "offset that defaults to 0. Returns {:data bytes :offset n}. A chunk may hold fewer bytes than "
     "the most it can, so the next offset is the offset plus the length of :data. An empty :data "
     "ends the image. Reading does not free the handle."},
    {"discard-capture", cfun_discard_capture,
     "(uniterm/discard-capture handle)\n\nFrees a capture's handle. Each tab holds a few handles, so "
     "free the ones you have read."},
    {"ask", cfun_ask,
     "(uniterm/ask form)\n\nShows a form to the user, waits for the answer, and returns the result "
     "as a struct. The form is a struct such as {:title \"Deploy\" :items [{:id :region :text "
     "\"Which region?\" :type :choice :choices [{:value \"us-east\" :label \"US East\"} {:value "
     "\"eu-west\"}]}] :actions [{:id :deploy "
     ":label \"Deploy\" :role :primary} {:id :cancel :role :cancel}]}. Keys, ids, and the words "
     ":type, :block, :level, :role, and :mode are keywords. Text and string defaults are "
     "strings, and so are the keys of a table block's :rows. Each choice is a struct of :value, "
     "which the answer names, an optional :label that the user sees, and an optional :detail shown "
     "under the label. With :other true the user may type an answer of their own, which comes back "
     "as {:other \"text\"}, in place of the value of a :choice or as one entry of a :multi. A "
     "default has the answer's shape. A submitted form returns {:form "
     "handle :submission 1 :action :deploy :answers {:region \"us-east\"}}. A cancel button "
     "returns {:form handle :outcome :cancelled :action :cancel}, and closing the form returns "
     "{:form handle :outcome :dismissed}. The form's handle is discarded however the call ends. "
     "A failure raises a struct of :kind and :message, where :kind is :bad-argument for a form "
     "uniterm refuses, :busy while this program or this window holds as many forms as it may, "
     ":refused, :rate-limited when the script is out of question turns, :ended when the form ended "
     "before the user answered it, or :failed. Ctrl-C stops "
     "the script and closes the form."},
    {NULL, NULL, NULL}};

/*
 * The helpers that are written in Janet over `ask`. Each asks one question and returns its answer,
 * or nil when the user cancelled or closed the form. The source runs once for each run, in a scope
 * that sees only the core environment and `ask`, and its public bindings join the module.
 */
static const char *const helper_names[] = {"ask-confirm", "ask-text",  "ask-choose",
                                           "ask-number",  "ask-color", "ask-file",
                                           "command-events", "next-command", "each-command"};

static const char helper_source[] =
    "(defn- answer-of [result]\n"
    "  (when (nil? (result :outcome)) ((result :answers) :answer)))\n"
    "\n"
    "(defn- question [prompt type extra]\n"
    "  (def item @{:id :answer :text prompt :type type :required true})\n"
    "  (eachp [key value] extra (when (not (nil? value)) (put item key value)))\n"
    "  (answer-of (ask {:items [(table/to-struct item)]})))\n"
    "\n"
    "(defn ask-confirm\n"
    "  \"(uniterm/ask-confirm prompt)\\n\\nAsks a yes or no question. Returns true for Yes, false for "
    "No, and nil when the user closed the form. A failure raises as ask does, "
    "including :rate-limited when the script is out of question turns.\""
    "\n"
    "  [prompt]\n"
    "  (def result (ask {:items [{:block :paragraph :text prompt}]\n"
    "                    :actions [{:id :yes :label \"Yes\" :role :primary}\n"
    "                              {:id :no :label \"No\" :role :cancel}]}))\n"
    "  (cond\n"
    "    (= (result :action) :yes) true\n"
    "    (= (result :outcome) :cancelled) false))\n"
    "\n"
    "(defn ask-text\n"
    "  \"(uniterm/ask-text prompt &named default pattern)\\n\\nAsks for one line of text. The "
    "pattern is an ECMA-262 regular expression that the text must match. Returns the text, or nil "
    "when the user cancelled or closed the form. A failure raises as ask does, "
    "including :rate-limited when the script is out of question turns.\""
    "\n"
    "  [prompt &named default pattern]\n"
    "  (question prompt :string\n"
    "           {:default default :validate (when pattern {:pattern pattern})}))\n"
    "\n"
    "(defn ask-choose\n"
    "  \"(uniterm/ask-choose prompt choices &named multiple other)\\n\\nAsks for one of the "
    "choices, which are strings, or with :multiple some of them, as an array. With :other the "
    "user may type an answer of their own, which is returned as a plain string, among the others "
    "with :multiple. A typed answer that equals a choice is refused. Returns nil when the user "
    "cancelled or closed the form. A failure raises as ask does, "
    "including :rate-limited when the script is out of question turns.\""
    "\n"
    "  [prompt choices &named multiple other]\n"
    "  (def answer\n"
    "    (question prompt (if multiple :multi :choice)\n"
    "             {:choices (map (fn [choice] {:value choice}) choices)\n"
    "              :other (when other true)}))\n"
    "  (defn plain [entry] (if (dictionary? entry) (entry :other) entry))\n"
    "  (if (indexed? answer) (map plain answer) (plain answer)))\n"
    "\n"
    "(defn ask-number\n"
    "  \"(uniterm/ask-number prompt &named integer min max)\\n\\nAsks for a number, a whole one "
    "with :integer. Returns the number, or nil when the user cancelled or closed the form."
    " A failure raises as ask does, "
    "including :rate-limited when the script is out of question turns.\""
    "\n"
    "  [prompt &named integer min max]\n"
    "  (question prompt (if integer :integer :number)\n"
    "           {:validate (when (or min max)\n"
    "                        (table/to-struct\n"
    "                          (merge (if min @{:minimum min} @{}) (if max @{:maximum max} @{}))))}))\n"
    "\n"
    "(defn ask-color\n"
    "  \"(uniterm/ask-color prompt)\\n\\nAsks for a color. Returns it as #rrggbbaa, or nil when the "
    "user cancelled or closed the form. A failure raises as ask does, "
    "including :rate-limited when the script is out of question turns.\""
    "\n"
    "  [prompt]\n"
    "  (question prompt :color {}))\n"
    "\n"
    "(defn ask-file\n"
    "  \"(uniterm/ask-file prompt &named mode types)\\n\\nAsks for a path. The mode is :open, the "
    "default, :directory, or :save, and the types are UTIs such as \\\"public.json\\\". Returns the "
    "path, or nil when the user cancelled or closed the form."
    " A failure raises as ask does, "
    "including :rate-limited when the script is out of question turns.\""
    "\n"
    "  [prompt &named mode types]\n"
    "  (question prompt :file {:mode mode :types types}))\n"
    "\n"
    "(def- longest-command-wait 30000)\n"
    "\n"
    "(defn- command-failure [kind message & more]\n"
    "  (error (struct :kind kind :message message ;more)))\n"
    "\n"
    "(defn- command-millis-left [limit]\n"
    "  (math/ceil (* 1000 (- limit (os/clock)))))\n"
    "\n"
    "(defn- fetch-commands [reader timeout]\n"
    "  (def reply (read-command-events (reader :cursor) timeout))\n"
    "  (when (nil? reply) (command-failure :interrupted \"the wait was interrupted\"))\n"
    "  (put reader :cursor (reply :cursor))\n"
    "  (each raw (reply :events)\n"
    "    (array/push (reader :queue)\n"
    "                {:name (keyword (raw :name)) :pane (raw :pane) :window (raw :window) :value (raw :value) :input (keyword (raw :input))}))\n"
    "  (def dropped (reply :dropped))\n"
    "  (when (> dropped 0)\n"
    "    (command-failure :dropped\n"
    "                     (string dropped \" command events were dropped before they were read\")\n"
    "                     :dropped dropped)))\n"
    "\n"
    "(defn command-events\n"
    "  \"(uniterm/command-events)\\n\\nReturns a reader for the events of the commands this script declared. The reader starts from now, so make it before the user can invoke a command. It holds its own cursor, so two readers never take each other's events. A script that declares no commands gets an error.\"\n"
    "  []\n"
    "  (def head (read-command-events nil 0))\n"
    "  @{:cursor (head :cursor) :queue @[] :commands (tuple ;(map keyword (head :commands)))})\n"
    "\n"
    "(defn next-command\n"
    "  \"(uniterm/next-command reader &opt timeout)\\n\\nReturns the next event as {:name :next-slide :pane id :window window-id :input :palette}, or nil when the timeout passes. The timeout is in milliseconds, and with none it waits for an event. The input is :palette, :menu-bar for a choice in the menu bar drop-down, or the key that invoked the command, such as :right. A menu bar event has no :pane and no :window. It has a :value, a string, when the user chose a group or list entry, and none for an action. When the app dropped events before the next one was read, it raises a struct of :kind :dropped and :dropped, the count. The reader has already moved past the drop, so the next call returns the next event and does not raise again.\"\n"
    "  [reader &opt timeout]\n"
    "  (def queue (reader :queue))\n"
    "  (def limit (when timeout (+ (os/clock) (/ timeout 1000))))\n"
    "  (var found nil)\n"
    "  (var done false)\n"
    "  (while (not done)\n"
    "    (if (empty? queue)\n"
    "      (let [left (if limit (max 0 (command-millis-left limit)) longest-command-wait)]\n"
    "        (fetch-commands reader (min longest-command-wait left))\n"
    "        (when (and (empty? queue) limit (<= left 0)) (set done true)))\n"
    "      (do (set found (queue 0)) (array/remove queue 0) (set done true))))\n"
    "  found)\n"
    "\n"
    "(defn- should-stop [stop event]\n"
    "  (cond\n"
    "    (nil? stop) false\n"
    "    (function? stop) (stop event)\n"
    "    (keyword? stop) (= stop (event :name))\n"
    "    (find |(= $ (event :name)) stop)))\n"
    "\n"
    "(defn each-command\n"
    "  \"(uniterm/each-command reader handlers &opt stop)\\n\\nCalls the handler for each event, in order, and does not return until it stops. The handlers are a struct or table from a command name to a function of the event, such as {:next-slide next :previous-slide previous}. An event with no handler is skipped. A handler key that names no command the script declared raises a :bad-argument failure before anything is read. It stops after a handler returns :stop, and after the event the stop rule names. The rule is a command name, a tuple or array of names, or a function of the event that returns true, and with none it never stops. It returns :stopped. Dropped events raise as next-command does.\"\n"
    "  [reader handlers &opt stop]\n"
    "  (each name (keys handlers)\n"
    "    (unless (find |(= $ name) (reader :commands))\n"
    "      (command-failure :bad-argument (string \"no command named \" name \" is declared\") :command name)))\n"
    "  (var outcome nil)\n"
    "  (while (nil? outcome)\n"
    "    (def event (next-command reader))\n"
    "    (def handler (get handlers (event :name)))\n"
    "    (def returned (when handler (handler event)))\n"
    "    (when (or (= returned :stop) (should-stop stop event)) (set outcome :stopped)))\n"
    "  outcome)\n";

const char *uniterm_janet_module_function(size_t index) {
    size_t cfuns = sizeof(uniterm_cfuns) / sizeof(uniterm_cfuns[0]) - 1;
    size_t helpers = sizeof(helper_names) / sizeof(helper_names[0]);

    if (index < cfuns) return uniterm_cfuns[index].name;

    return index - cfuns < helpers ? helper_names[index - cfuns] : NULL;
}

/*
 * Defines the helpers in Janet over `ask` and puts them in the module. The caller roots `module`.
 * The helper source runs Janet code, which can collect, so the scope is rooted here until its
 * bindings are copied out.
 */
static int helper_gc_stress;

void uniterm_janet_set_helper_gc_stress(int enabled) {
    helper_gc_stress = enabled;
}

static void register_helpers(JanetTable *env, JanetTable *module) {
    JanetTable *scope = janet_table(0);
    Janet ignored;

    janet_gcroot(janet_wrap_table(scope));

    scope->proto = env;
    janet_table_put(scope, janet_csymbolv("ask"),
                    janet_table_get(module, janet_csymbolv("ask")));
    janet_table_put(scope, janet_csymbolv("read-command-events"),
                    janet_table_get(module, janet_csymbolv("read-command-events")));

    if (helper_gc_stress) janet_collect();

    if (janet_dostring(scope, helper_source, "uniterm-module", &ignored) != 0) {
        janet_gcunroot(janet_wrap_table(scope));
        janet_panic("the uniterm module's helpers did not install");
    }

    for (size_t index = 0; index < sizeof(helper_names) / sizeof(helper_names[0]); index++) {
        Janet name = janet_csymbolv(helper_names[index]);

        janet_table_put(module, name, janet_table_get(scope, name));
    }

    janet_gcunroot(janet_wrap_table(scope));
}

/*
 * The browser helpers, which `(import uniterm/browser)` finds as a built-in module. The source
 * runs in a scope that sees the core environment and `send-command`, as `uniterm/send-command`
 * does, so a helper holds no host access of its own.
 */
static const char *const browser_helper_names[] = {"capabilities", "events", "wait-for",
                                                    "each-event", "run-script", "await-result", "pdf",
                                                    "find-text", "await-bytes", "await-find", "page-settings",
                                                    "get-cookies", "set-cookie", "await-cookies",
                                                    "click", "scroll", "press-key", "type-text",
                                                    "watch-resource-loads", "run-gesture-script",
                                                    "set-device-scale", "set-timezone",
                                                    "watch-console", "watch-network",
                                                    "get-response-body", "await-body",
                                                    "add-interception", "remove-interception",
                                                    "continue-request", "mock-response",
                                                    "fail-request", "set-cache-disabled",
                                                    "set-network-throttle", "watch-debugger",
                                                    "set-breakpoint", "remove-breakpoint", "pause",
                                                    "resume", "step", "set-pause-on-exceptions",
                                                    "evaluate-on-frame", "get-matched-styles",
                                                    "start-profile", "stop-profile",
                                                    "take-heap-snapshot", "await-debug-result",
                                                    "watch-raw", "raw-subscribe", "send-raw",
                                                    "next-raw-events", "await-raw-result",
                                                    "save-tabs", "wait-save", "discard-save"};

static const char browser_helper_source[] =
    "(defn capabilities\n"
    "  \"(browser/capabilities pane)\n"
    "\n"
    "Returns the capabilities this build of the browser has, as a struct keyed by capability, such as {:browser/events true}. The pane is a browser pane identity. A uniterm that predates the browser capabilities refuses the command as :bad-argument, which reads as an empty set, so a script can check before it relies on something. Any other failure is raised as it came.\"\n"
    "  [pane]\n"
    "  (def outcome (protect (send-command pane :browser [0 0] :capabilities)))\n"
    "  (cond\n"
    "    (outcome 0) (get (outcome 1) :available {})\n"
    "    (and (struct? (outcome 1)) (= ((outcome 1) :kind) :bad-argument)) {}\n"
    "    (error (outcome 1))))\n"
    "\n"
    "(def- longest-wait 30000)\n"
    "\n"
    "(defn- failure [kind message & more]\n"
    "  (error (struct :kind kind :message message ;more)))\n"
    "\n"
    "(defn- millis-left [limit]\n"
    "  (math/ceil (* 1000 (- limit (os/clock)))))\n"
    "\n"
    "(defn- next-events [tab arguments]\n"
    "  # A change of control ends what a cursor or a waiter held. The refusal names it, and the number\n"
    "  # is read with a call that has no cursor, since the number is not part of the failure.\n"
    "  (def outcome (protect (send-command tab :browser [0 0] :next-events arguments)))\n"
    "  (cond\n"
    "    (outcome 0) (outcome 1)\n"
    "    (and (struct? (outcome 1)) (= ((outcome 1) :kind) :ended))\n"
    "    (do\n"
    "      (def message (get (outcome 1) :message \"the page events ended\"))\n"
    "      (def follow (protect (send-command tab :browser [0 0] :next-events {})))\n"
    "      (def number (when (follow 0) (get (follow 1) :changed)))\n"
    "      (if number\n"
    "        (failure :ended message :change number)\n"
    "        (failure :ended message)))\n"
    "    (error (outcome 1))))\n"
    "\n"
    "(defn- fetch [reader timeout on-drop]\n"
    "  (def reply\n"
    "    (next-events (reader :tab) {:cursor (reader :cursor) :timeout-ms timeout}))\n"
    "  (when (nil? reply) (failure :interrupted \"the wait was interrupted\"))\n"
    "  (array/concat (reader :queue) (reply :events))\n"
    "  (put reader :cursor (reply :cursor))\n"
    "  (def dropped (reply :dropped))\n"
    "  (when (> dropped 0)\n"
    "    (if on-drop\n"
    "      (on-drop dropped)\n"
    "      (failure :dropped (string dropped \" page events were dropped before they were read\")\n"
    "               :dropped dropped))))\n"
    "\n"
    "(defn- take-matching [reader accept? on-dialog]\n"
    "  (def queue (reader :queue))\n"
    "  (var found nil)\n"
    "  (var index 0)\n"
    "  (while (and (nil? found) (< index (length queue)))\n"
    "    (def event (queue index))\n"
    "    (cond\n"
    "      (accept? event)\n"
    "      (do (array/remove queue index) (set found event))\n"
    "\n"
    "      (= (event :kind) \"dialog-opened\")\n"
    "      (do\n"
    "        (array/remove queue index)\n"
    "        (if on-dialog\n"
    "          (on-dialog event)\n"
    "          (failure :dialog \"a dialog opened while waiting\" :dialog event)))\n"
    "\n"
    "      (++ index)))\n"
    "  found)\n"
    "\n"
    "(defn- take-event [reader kind on-dialog]\n"
    "  (take-matching reader |(= ($ :kind) kind) on-dialog))\n"
    "\n"
    "(defn events\n"
    "  \"(browser/events pane tab &named :cursor)\n"
    "\n"
    "Returns a reader for the page events of a tab this script opened. The reader starts from now, so make it before the action whose events matter, and no event between the action and the first read is missed. A tab the script has just opened has already begun loading, so pass the :cursor that the open command answered with, and the reader starts there and sees the load. The pane is a browser pane identity and the tab is the tab's identity. A uniterm with no page events raises an :unsupported failure. A :cursor from before a change of control of the pane raises an :ended failure, which carries :change, the number of the change, when the pane reports one. Make a new reader after it.\"\n"
    "  [pane tab &named cursor]\n"
    "  (unless ((capabilities pane) :browser/events)\n"
    "    (failure :unsupported \"this uniterm does not report browser page events\"))\n"
    "  (def head\n"
    "    (next-events tab (if cursor {:cursor cursor :timeout-ms 0} {})))\n"
    "  (def reader @{:tab tab :cursor (head :cursor) :kinds (head :kinds) :queue @[]})\n"
    "  (when cursor\n"
    "    (array/concat (reader :queue) (head :events))\n"
    "    (when (> (head :dropped) 0)\n"
    "      (failure :dropped (string (head :dropped) \" page events were dropped before they were read\")\n"
    "               :dropped (head :dropped))))\n"
    "  reader)\n"
    "\n"
    "(defn wait-for\n"
    "  \"(browser/wait-for reader kind deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Waits up to deadline milliseconds for the next event of kind, a string such as \\\"navigation-finished\\\", and returns it. Events passed over stay queued in the reader. A dialog that opens while waiting goes to :on-dialog, and with no handler it raises a :dialog failure that carries it. Dropped events go to :on-drop, and with no handler raise a :dropped failure that carries the count. A kind the caller's permissions hide raises a :hidden-kind failure at once. A deadline that passes raises a :timeout failure. A change of control of the pane, such as the user's Disconnect and Enable, ends the reader. The wait then raises an :ended failure that carries :change, the number of the change, when the pane reports one. Make a new reader after it.\"\n"
    "  [reader kind deadline &named on-dialog on-drop]\n"
    "  (def kind (string kind))\n"
    "  (unless (find |(= $ kind) (reader :kinds))\n"
    "    (failure :hidden-kind (string \"this controller's permissions do not show \" kind \" events\")))\n"
    "  (def limit (+ (os/clock) (/ deadline 1000)))\n"
    "  (var found (take-event reader kind on-dialog))\n"
    "  (while (nil? found)\n"
    "    (def left (millis-left limit))\n"
    "    (when (<= left 0) (failure :timeout (string \"no \" kind \" event came in \" deadline \" ms\")))\n"
    "    (fetch reader (min longest-wait left) on-drop)\n"
    "    (set found (take-event reader kind on-dialog)))\n"
    "  found)\n"
    "\n"
    "(defn each-event\n"
    "  \"(browser/each-event reader handler &named :deadline :stop-on :on-dialog :on-drop)\n"
    "\n"
    "Calls handler with each event, in order, until the handler returns :stop, an event of kind :stop-on has been handled, or :deadline milliseconds pass, which is 30000 when not given. It returns :stopped or :deadline. A dialog goes to :on-dialog, and with no handler raises a :dialog failure that carries it. Dropped events go to :on-drop, and with no handler raise a :dropped failure. A handler may call wait-for on the same reader. A change of control of the pane ends the reader, and the call raises an :ended failure that carries :change, the number of the change, when the pane reports one.\"\n"
    "  [reader handler &named deadline stop-on on-dialog on-drop]\n"
    "  (default deadline 30000)\n"
    "  (def limit (+ (os/clock) (/ deadline 1000)))\n"
    "  (def queue (reader :queue))\n"
    "  (var outcome nil)\n"
    "  (while (nil? outcome)\n"
    "    (if (empty? queue)\n"
    "      (let [left (millis-left limit)]\n"
    "        (if (<= left 0)\n"
    "          (set outcome :deadline)\n"
    "          (fetch reader (min longest-wait left) on-drop)))\n"
    "      (let [event (queue 0)]\n"
    "        (array/remove queue 0)\n"
    "        (if (= (event :kind) \"dialog-opened\")\n"
    "          (if on-dialog\n"
    "            (on-dialog event)\n"
    "            (failure :dialog \"a dialog opened while waiting\" :dialog event))\n"
    "          (when (or (= (handler event) :stop) (and stop-on (= (event :kind) (string stop-on))))\n"
    "            (set outcome :stopped))))))\n"
    "  outcome)\n"
    "\n"
    "(defn- parse-one [text]\n"
    "  (def p (parser/new))\n"
    "  (def [consumed] (protect (do (parser/consume p text) (parser/consume p \"\\n\"))))\n"
    "  (unless (and consumed (= (parser/status p) :root))\n"
    "    (failure :malformed \"the result is not one complete form\"))\n"
    "  (unless (parser/has-more p)\n"
    "    (failure :malformed \"the result holds no form\"))\n"
    "  (def value (parser/produce p))\n"
    "  (when (parser/has-more p)\n"
    "    (failure :malformed \"the result holds more than one form\"))\n"
    "  value)\n"
    "\n"
    "(defn- discard [tab handle]\n"
    "  (protect (send-command tab :browser [0 0] :discard-result {:handle handle})))\n"
    "\n"
    "(defn- read-whole [tab handle error-kind]\n"
    "  (def out @\"\")\n"
    "  (var offset 0)\n"
    "  (var done false)\n"
    "  (while (not done)\n"
    "    (def chunk (send-command tab :browser [0 0] :read-result {:handle handle :offset offset}))\n"
    "    (when (chunk :pending)\n"
    "      (failure :malformed \"the result was not finished when it was read\"))\n"
    "    (when (chunk :error)\n"
    "      (failure error-kind (get-in chunk [:error :message] \"the call failed\") :error (chunk :error)))\n"
    "    (def data (chunk :data))\n"
    "    (if (zero? (length data))\n"
    "      (set done true)\n"
    "      (do\n"
    "        (buffer/push out data)\n"
    "        (set offset (+ offset (length data))))))\n"
    "  (string out))\n"
    "\n"
    "(defn run-script\n"
    "  \"(browser/run-script tab source &named :arguments :frame :world)\n"
    "\n"
    "Runs JavaScript in a tab this script opened, and returns the handle the result is read under.\n"
    "\n"
    "The source is the body of an async function. :arguments is a struct of named values the source can use. :frame names a frame from list-frames. :world is :isolated, the default, or :page.\n"
    "\n"
    "A handle made here belongs to the form that made it until the form ends. A Ctrl-C that stops the form while it waits frees a handle no later form holds. Pass it to await-result, or discard it with discard-result.\"\n"
    "  [tab source &named arguments frame world]\n"
    "  (def body @{:source source})\n"
    "  (when arguments (put body :arguments arguments))\n"
    "  (when frame (put body :frame frame))\n"
    "  (when world (put body :world world))\n"
    "  (def handle ((send-command tab :browser [0 0] :run-script body) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn- await-handle [reader handle deadline on-dialog on-drop finished-kind error-kind read]\n"
    "  (def tab (reader :tab))\n"
    "  (defer (do (unguard-handle handle) (discard tab handle))\n"
    "    (unless (find |(= $ finished-kind) (reader :kinds))\n"
    "      (failure :hidden-kind (string \"this controller's permissions do not show \" finished-kind \" events\")))\n"
    "    (def limit (+ (os/clock) (/ deadline 1000)))\n"
    "    (def finished?\n"
    "      |(and (= ($ :kind) finished-kind) (= ($ :handle) handle)))\n"
    "    (var found (take-matching reader finished? on-dialog))\n"
    "    (var lost false)\n"
    "    (def noted-drop (or on-drop (fn [n] (set lost true))))\n"
    "    (while (and (nil? found) (not lost))\n"
    "      (def left (millis-left limit))\n"
    "      (when (<= left 0) (failure :timeout (string \"no result came in \" deadline \" ms\")))\n"
    "      (fetch reader (min longest-wait left) noted-drop)\n"
    "      (set found (take-matching reader finished? on-dialog)))\n"
    "    (read (read-whole tab handle error-kind))))\n"
    "\n"
    "(defn await-result\n"
    "  \"(browser/await-result reader handle deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Waits up to deadline milliseconds for the result behind a handle, reads every chunk, and returns the whole value. The handle is discarded on every way out. It takes a handle from run-script. A find-text handle goes to await-find, and a pdf handle to await-bytes.\n"
    "\n"
    "The text is read with a parser that takes exactly one complete form and never evaluates it. An object arrives as a struct with string keys, a JavaScript null as :null, and NaN and the infinities as the strings \\\"NaN\\\", \\\"Infinity\\\", and \\\"-Infinity\\\".\n"
    "\n"
    "A script that threw, or whose result was refused, raises a :script failure that carries the :error. A dialog that opens while waiting goes to :on-dialog, and with no handler raises a :dialog failure. Events dropped while waiting go to :on-drop, and with no handler are not an error, since the result outlives the event.\n"
    "\n"
    "A deadline that passes raises a :timeout failure. A controller that does not see script-finished events raises a :hidden-kind failure at once.\"\n"
    "  [reader handle deadline &named on-dialog on-drop]\n"
    "  (await-handle reader handle deadline on-dialog on-drop \"script-finished\" :script parse-one))\n"
    "\n"
    "(defn await-bytes\n"
    "  \"(browser/await-bytes reader handle deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Like await-result for the handle pdf made, and returns the document's raw bytes as a string, with no parsing. It waits for a capture-finished event, so a controller without pane capture raises a :hidden-kind failure at once. A PDF that failed raises a :capture failure that carries the :error.\"\n"
    "  [reader handle deadline &named on-dialog on-drop]\n"
    "  (await-handle reader handle deadline on-dialog on-drop \"capture-finished\" :capture identity))\n"
    "\n"
    "(defn await-find\n"
    "  \"(browser/await-find reader handle deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Waits for the answer to a find-text handle and returns {\\\"match-found\\\" true} or {\\\"match-found\\\" false}, read as one form like await-result. It waits for a capture-finished event, so a controller without pane capture raises a :hidden-kind failure at once. A find that failed raises a :capture failure that carries the :error.\"\n"
    "  [reader handle deadline &named on-dialog on-drop]\n"
    "  (await-handle reader handle deadline on-dialog on-drop \"capture-finished\" :capture parse-one))\n"
    "\n"
    "(defn pdf\n"
    "  \"(browser/pdf tab)\n"
    "\n"
    "Writes the whole page of a tab this script opened as a PDF, and returns the handle the document is read under. Needs pane capture. Pass the handle to await-bytes, or discard it with discard-result. A handle made here belongs to the form that made it until the form ends, as run-script's does.\"\n"
    "  [tab]\n"
    "  (def handle ((send-command tab :browser [0 0] :pdf {}) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn find-text\n"
    "  \"(browser/find-text tab text &named :case-sensitive :backwards :wraps)\n"
    "\n"
    "Looks for text in the page of a tab this script opened, and returns the handle the answer is read under. Needs pane capture. A match is selected in the page and scrolled into view. Pass the handle to await-find. :wraps is true unless given as false.\"\n"
    "  [tab text &named case-sensitive backwards wraps]\n"
    "  (def body @{:text text})\n"
    "  (unless (nil? case-sensitive) (put body :case-sensitive case-sensitive))\n"
    "  (unless (nil? backwards) (put body :backwards backwards))\n"
    "  (unless (nil? wraps) (put body :wraps wraps))\n"
    "  (def handle ((send-command tab :browser [0 0] :find body) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn await-cookies\n"
    "  \"(browser/await-cookies reader handle deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Like await-result for the handle get-cookies or set-cookie made. A read returns an array of cookies and a write returns the cookie as written, each a struct with string keys: \\\"name\\\", \\\"value\\\", \\\"domain\\\", \\\"host-only\\\", \\\"path\\\", \\\"secure\\\", \\\"http-only\\\", \\\"same-site\\\", and \\\"expires\\\", where a session cookie has :null for \\\"expires\\\". It waits for a cookies-finished event, so a controller without browser cookies raises a :hidden-kind failure at once. A call that failed raises a :cookies failure that carries the :error.\"\n"
    "  [reader handle deadline &named on-dialog on-drop]\n"
    "  (await-handle reader handle deadline on-dialog on-drop \"cookies-finished\" :cookies parse-one))\n"
    "\n"
    "(defn get-cookies\n"
    "  \"(browser/get-cookies tab origin)\n"
    "\n"
    "Reads the cookies an origin sees, HttpOnly ones included, and returns the handle the list is read under. The origin is an http or https address that a tab this script opened has loaded, and any other origin raises an error. Needs browser cookies. Pass the handle to await-cookies. A handle made here belongs to the form that made it until the form ends, as run-script's does.\"\n"
    "  [tab origin]\n"
    "  (def handle ((send-command tab :browser [0 0] :get-cookies {:origin origin}) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn set-cookie\n"
    "  \"(browser/set-cookie tab origin name value &named :domain :path :secure :http-only :same-site :expires)\n"
    "\n"
    "Writes one cookie for an origin that a tab this script opened has loaded, and returns the handle the cookie as written is read under. The cookie belongs to the origin's host alone. A :domain is refused, even the host's own, since a cookie with a domain would reach hosts this script's tabs have not loaded. :path is / unless given. :same-site is :lax or :strict. :expires is seconds since 1970 and must lie in the future, and with none the cookie lasts until the browser quits. The cookie goes into the browser's own store, so it stays after the run ends. Needs browser cookies. Pass the handle to await-cookies.\"\n"
    "  [tab origin name value &named domain path secure http-only same-site expires]\n"
    "  (def body @{:origin origin :name name :value value})\n"
    "  (unless (nil? domain) (put body :domain domain))\n"
    "  (unless (nil? path) (put body :path path))\n"
    "  (unless (nil? secure) (put body :secure secure))\n"
    "  (unless (nil? http-only) (put body :http-only http-only))\n"
    "  (unless (nil? same-site) (put body :same-site (string same-site)))\n"
    "  (unless (nil? expires) (put body :expires expires))\n"
    "  (def handle ((send-command tab :browser [0 0] :set-cookie body) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn click\n"
    "  \"(browser/click tab x y &named :count)\n"
    "\n"
    "Clicks a point of the page of a tab this script opened, as the user's click does, and returns {:events n}. x and y are points from the page's top-left corner and must lie inside it. :count 2 or 3 is a double or triple click. The click moves keyboard focus to the tab, and the page sees trusted mouse events with user activation, which lets it open a pop-up, write the clipboard, enter fullscreen, or play sound. The tab must be the selected one. Needs browser input.\"\n"
    "  [tab x y &named count]\n"
    "  (def body @{:x x :y y})\n"
    "  (unless (nil? count) (put body :count count))\n"
    "  (send-command tab :browser [0 0] :click body))\n"
    "\n"
    "(defn scroll\n"
    "  \"(browser/scroll tab x y &named :delta-x :delta-y)\n"
    "\n"
    "Scrolls the page of a tab this script opened with a scroll wheel at a point, and returns {:events n}. The deltas are in points. A positive :delta-y scrolls down and a positive :delta-x scrolls right. Name at least one that is not zero. The tab must be the selected one. A scroll sent before the page's first frame may be dropped with no sign. Needs browser input.\"\n"
    "  [tab x y &named delta-x delta-y]\n"
    "  (def body @{:x x :y y})\n"
    "  (unless (nil? delta-x) (put body :delta-x delta-x))\n"
    "  (unless (nil? delta-y) (put body :delta-y delta-y))\n"
    "  (send-command tab :browser [0 0] :scroll body))\n"
    "\n"
    "(defn press-key\n"
    "  \"(browser/press-key tab key &named :modifiers)\n"
    "\n"
    "Presses and releases one key in a tab this script opened, and returns {:events n}. key is one character, or a name given as a keyword or string: :enter, :tab, :escape, :backspace, :delete, :space, :left, :right, :up, :down, :home, :end, :page-up, or :page-down. :modifiers is a tuple of :shift, :alt, and :control. :command is refused, since a command key is a window or menu key, which no script's input reaches. A tab that does not hold keyboard focus takes it first, and when it cannot, nothing is sent. The tab must be the selected one. Needs browser input.\"\n"
    "  [tab key &named modifiers]\n"
    "  (def body @{:key (string key)})\n"
    "  (unless (nil? modifiers) (put body :modifiers (tuple ;(map string modifiers))))\n"
    "  (send-command tab :browser [0 0] :press-key body))\n"
    "\n"
    "(defn type-text\n"
    "  \"(browser/type-text tab text)\n"
    "\n"
    "Types text into a tab this script opened, one key press per character, and returns {:events n}. A newline is the enter key. The text is at most 512 characters. A tab that does not hold keyboard focus takes it first, and when it cannot, nothing is sent. The tab must be the selected one. Needs browser input.\"\n"
    "  [tab text]\n"
    "  (send-command tab :browser [0 0] :type-text {:text text}))\n"
    "\n"
    "(defn watch-resource-loads\n"
    "  \"(browser/watch-resource-loads tab &opt enabled)\n"
    "\n"
    "Starts, or with false stops, the report of the resource loads of a tab this script opened, and returns {:watching b}. Each load that completes becomes a resource-loaded event with :url, :method, :type, :status, :mime, :cached, :error, and the frame, and never a header or a body. Read them with events and each-event. Loads are not watched until this call, and watching ends with the run. Needs browser network read.\"\n"
    "  [tab &opt enabled]\n"
    "  (send-command tab :browser [0 0] :watch-resource-loads (if (nil? enabled) {} {:enabled enabled})))\n"
    "\n"
    "(defn watch-console\n"
    "  \"(browser/watch-console tab &opt enabled)\n"
    "\n"
    "Starts, or with false stops, the report of the console of a tab this script opened, and returns {:watching b}. Each console message becomes a console-message event and each error the page does not catch an uncaught-exception event, with :level, :source, :text cut to 1024 bytes, :url, :line, :column, up to 8 :args as text, and for an error up to 4 :frames. A dedicated worker started after the watch began adds :worker. A console-watch event reports :state ready, lost with a :reason and :count, or stopped with a :reason such as user-inspector. A stopped watch starts again only by this call. Messages from before the call are not reported. While a tab is watched its context menu offers Inspect Element. Needs browser console.\"\n"
    "  [tab &opt enabled]\n"
    "  (send-command tab :browser [0 0] :watch-console (if (nil? enabled) {} {:enabled enabled})))\n"
    "\n"
    "(defn watch-network\n"
    "  \"(browser/watch-network tab &opt enabled)\n"
    "\n"
    "Starts, or with false stops, the report of the network of a tab this script opened, and returns {:watching b}. Each request becomes a network-request event with :request, :url, :method, :type, :headers as a list of [name value] pairs, :header-count, and :post-bytes, each response a network-response event with :status, :mime, and :headers, and each end or failure a network-finished event with :size and :failed. :request is a reference that get-response-body takes. Headers carry cookies and authorization. A network-watch event reports :state ready, lost with a :reason and :count, or stopped with a :reason such as user-inspector. A stopped watch starts again only by this call. Loads from before the call are not reported. While a tab is watched its context menu offers Inspect Element. Needs browser network read.\"\n"
    "  [tab &opt enabled]\n"
    "  (send-command tab :browser [0 0] :watch-network (if (nil? enabled) {} {:enabled enabled})))\n"
    "\n"
    "(defn get-response-body\n"
    "  \"(browser/get-response-body tab request)\n"
    "\n"
    "Reads the body of one finished request of a watched tab, by the :request reference of its events, and returns the handle the body is read under. A body past 2 MiB, or past 8 MiB for a binary fetch or XHR, a body whose size is not known, a response that is not finished, and a reference from another run or another page raise an error before anything is fetched. WebKit no longer holding the body is an :expired failure, and the request is never made again. A tab reads one body at a time. Needs browser network read. Pass the handle to await-body. A handle made here belongs to the form that made it until the form ends, as run-script's does.\"\n"
    "  [tab request]\n"
    "  (def handle ((send-command tab :browser [0 0] :get-response-body {:request request}) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn await-body\n"
    "  \"(browser/await-body reader handle deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Like await-result for the handle get-response-body made, and returns the body's raw bytes as a string, with no parsing. It waits for a body-finished event, so a controller without browser network read raises a :hidden-kind failure at once. A body that did not arrive raises a :body failure that carries the :error.\"\n"
    "  [reader handle deadline &named on-dialog on-drop]\n"
    "  (await-handle reader handle deadline on-dialog on-drop \"body-finished\" :body identity))\n"
    "\n"
    "(defn add-interception\n"
    "  \"(browser/add-interception tab url &named :stage :regex :case-sensitive)\n"
    "\n"
    "Adds a rule that holds the requests of a tab this script opened whose whole address is url, and returns {:rule r}. With :regex true the url is a regular expression that is matched anywhere in the address. :stage is :request, the default, which holds a request before it is sent, or :response, which holds it after the server answered. A held request becomes a network-intercepted event with :intercept, :stage, :rule, :url, and :method or :status, and waits for continue-request, mock-response, or fail-request. A request nobody answers within 30 seconds continues unmodified and a late answer is refused as expired. A rule applies once its network-control event reports :state rule-ready, so wait for that before a page action that should be held. A rule WebKit refuses is reported as :state rule-failed with a :reason, and it is gone. After a cross-site navigation swaps the page, requests pass unheld until a network-control event reports :state reapplied. A regular expression matches anywhere in the address, an address over 2048 characters is not matched and continues, and a pathological pattern can stall interception. At most 32 rules, patterns of 2048 bytes. Rules end with the run. While a tab is controlled its context menu offers Inspect Element. Needs browser network control.\"\n"
    "  [tab url &named stage regex case-sensitive]\n"
    "  (def body @{:url url :stage (string (or stage :request))})\n"
    "  (unless (nil? regex) (put body :regex regex))\n"
    "  (unless (nil? case-sensitive) (put body :case-sensitive case-sensitive))\n"
    "  (send-command tab :browser [0 0] :add-interception body))\n"
    "\n"
    "(defn remove-interception\n"
    "  \"(browser/remove-interception tab rule)\n"
    "\n"
    "Removes a rule that add-interception returned. A request the rule already holds stays held until it is answered or its time runs out. A request sent after the removal is never held by it. Needs browser network control.\"\n"
    "  [tab rule]\n"
    "  (send-command tab :browser [0 0] :remove-interception {:rule rule}))\n"
    "\n"
    "(defn- pairs-of\n"
    "  [items]\n"
    "  (tuple ;(map (fn [pair] (tuple (string (get pair 0)) (string (get pair 1)))) items)))\n"
    "\n"
    "(defn continue-request\n"
    "  \"(browser/continue-request tab intercept &named :url :method :post-data :set-headers :remove-headers)\n"
    "\n"
    "Lets a held request go on, and returns {:answered true} at once. With no named argument the request goes on unchanged. At the request stage :url, :method, :post-data, :set-headers as a tuple of [name value] pairs, and :remove-headers as a tuple of names change the request. A header edit applies on top of the request's own headers, and at most 16 edits are taken. A held response cannot be changed, only replaced by mock-response. A WebKit refusal after the answer, such as a request that is gone, arrives as a network-control event with :state answer-failed. Needs browser network control.\"\n"
    "  [tab intercept &named url method post-data set-headers remove-headers]\n"
    "  (def body @{:intercept intercept})\n"
    "  (unless (nil? url) (put body :url url))\n"
    "  (unless (nil? method) (put body :method method))\n"
    "  (unless (nil? post-data) (put body :post-data post-data))\n"
    "  (unless (nil? set-headers) (put body :set-headers (pairs-of set-headers)))\n"
    "  (unless (nil? remove-headers) (put body :remove-headers (tuple ;(map string remove-headers))))\n"
    "  (send-command tab :browser [0 0] :continue-request body))\n"
    "\n"
    "(defn mock-response\n"
    "  \"(browser/mock-response tab intercept status &named :status-text :mime :headers :body :base64)\n"
    "\n"
    "Answers a held request with a response the script writes, and returns {:answered true} at once. At the request stage the server never sees the request. At the response stage the page gets this response in place of the server's. :body is text and :base64 is the body as base64, each at most 16 KiB decoded. :headers is a tuple of [name value] pairs. :mime defaults to text/plain. Needs browser network control.\"\n"
    "  [tab intercept status &named status-text mime headers body base64]\n"
    "  (def fields @{:intercept intercept :status status})\n"
    "  (unless (nil? status-text) (put fields :status-text status-text))\n"
    "  (unless (nil? mime) (put fields :mime mime))\n"
    "  (unless (nil? headers) (put fields :headers (pairs-of headers)))\n"
    "  (unless (nil? body) (put fields :body body))\n"
    "  (unless (nil? base64) (put fields :base64 base64))\n"
    "  (send-command tab :browser [0 0] :mock-response fields))\n"
    "\n"
    "(defn fail-request\n"
    "  \"(browser/fail-request tab intercept &named :error)\n"
    "\n"
    "Fails a request held at the request stage, so the page sees a network error and the server never sees the request, and returns {:answered true} at once. :error is :general, the default, :access-control, :cancellation, or :timeout. A response cannot be failed, only replaced by mock-response. Needs browser network control.\"\n"
    "  [tab intercept &named error]\n"
    "  (send-command tab :browser [0 0] :fail-request {:intercept intercept :error (string (or error :general))}))\n"
    "\n"
    "(defn set-cache-disabled\n"
    "  \"(browser/set-cache-disabled tab &opt disabled)\n"
    "\n"
    "Turns the cache off for the page of a tab this script opened with true, turns it on with false, and gives it back to the inspector's own setting with no argument, and returns {:disabled d}. It reaches this tab alone and ends with the run. The hidden inspector keeps storage of its own, so the user's Disable Caches choice in Web Inspector never reaches the tab. Needs browser network control.\"\n"
    "  [tab &opt disabled]\n"
    "  (send-command tab :browser [0 0] :set-cache-disabled (if (nil? disabled) {} {:disabled disabled})))\n"
    "\n"
    "(defn set-network-throttle\n"
    "  \"(browser/set-network-throttle tab &named :latency-ms :download-kbps :upload-kbps :offline)\n"
    "\n"
    "Would slow the network of a tab this script opened. This build refuses it as :unsupported-capability, naming browser/network-throttle, since this WebKit's inspector protocol has no command for it. Needs browser network control.\"\n"
    "  [tab &named latency-ms download-kbps upload-kbps offline]\n"
    "  (def body @{})\n"
    "  (unless (nil? latency-ms) (put body :latency-ms latency-ms))\n"
    "  (unless (nil? download-kbps) (put body :download-kbps download-kbps))\n"
    "  (unless (nil? upload-kbps) (put body :upload-kbps upload-kbps))\n"
    "  (unless (nil? offline) (put body :offline offline))\n"
    "  (send-command tab :browser [0 0] :set-network-throttle body))\n"
    "\n"
    "(defn watch-debugger\n"
    "  \"(browser/watch-debugger tab &opt enabled)\n"
    "\n"
    "Starts, or with false stops, controller debugging of a tab this script opened, and returns {:debugging b}. It opens a hidden Web Inspector on the tab, so the page's context menu offers Inspect Element until it ends. A debugger event with :state \\\"ready\\\" says breakpoints and pauses work. A page's own debugger statement never pauses it. A paused page resumes at 30 seconds, when the user presses Resume or Stop in the pane, and when the run ends, and debugging then stays off until this starts it again. Needs browser debug.\"\n"
    "  [tab &opt enabled]\n"
    "  (send-command tab :browser [0 0] :watch-debugger (if (nil? enabled) {} {:enabled enabled})))\n"
    "\n"
    "(defn set-breakpoint\n"
    "  \"(browser/set-breakpoint tab line &named :url :url-regex :column)\n"
    "\n"
    "Sets a breakpoint at a line of a script of a tab this script debugs, by the script's whole :url or by a :url-regex its address matches, and returns {:breakpoint b} at once. The pause arrives as a debugger-paused event with :frames. Needs browser debug.\"\n"
    "  [tab line &named url url-regex column]\n"
    "  (def body @{:line line})\n"
    "  (unless (nil? url) (put body :url url))\n"
    "  (unless (nil? url-regex) (put body :url-regex url-regex))\n"
    "  (unless (nil? column) (put body :column column))\n"
    "  (send-command tab :browser [0 0] :set-breakpoint body))\n"
    "\n"
    "(defn remove-breakpoint\n"
    "  \"(browser/remove-breakpoint tab breakpoint)\n"
    "\n"
    "Removes a breakpoint that set-breakpoint returned. Needs browser debug.\"\n"
    "  [tab breakpoint]\n"
    "  (send-command tab :browser [0 0] :remove-breakpoint {:breakpoint breakpoint}))\n"
    "\n"
    "(defn pause\n"
    "  \"(browser/pause tab)\n"
    "\n"
    "Asks a tab this script debugs to pause at its next statement, and returns {:pausing true}. The pause arrives as a debugger-paused event. Needs browser debug.\"\n"
    "  [tab]\n"
    "  (send-command tab :browser [0 0] :pause {}))\n"
    "\n"
    "(defn resume\n"
    "  \"(browser/resume tab)\n"
    "\n"
    "Resumes a paused tab this script debugs, and returns {:resumed true}. Needs browser debug.\"\n"
    "  [tab]\n"
    "  (send-command tab :browser [0 0] :resume {}))\n"
    "\n"
    "(defn step\n"
    "  \"(browser/step tab kind)\n"
    "\n"
    "Steps a paused tab this script debugs, with kind :over, :into, or :out, and returns {:stepping true}. The next pause arrives as a debugger-paused event. Needs browser debug.\"\n"
    "  [tab kind]\n"
    "  (send-command tab :browser [0 0] :step {:kind (string kind)}))\n"
    "\n"
    "(defn set-pause-on-exceptions\n"
    "  \"(browser/set-pause-on-exceptions tab state)\n"
    "\n"
    "Pauses a tab this script debugs on no exception with :none, on uncaught ones with :uncaught, or on every one with :all. Needs browser debug.\"\n"
    "  [tab state]\n"
    "  (send-command tab :browser [0 0] :set-pause-on-exceptions {:state (string state)}))\n"
    "\n"
    "(defn evaluate-on-frame\n"
    "  \"(browser/evaluate-on-frame tab frame expression &named :gesture)\n"
    "\n"
    "Evaluates expression in the frame with that index of the current pause, signed in as the user, and returns the handle the result is read under. With :gesture true the page sees user activation, which needs browser input as well. Needs browser debug and browser script, and the tab is rebuilt when the run ends.\"\n"
    "  [tab frame expression &named gesture]\n"
    "  (def body @{:frame frame :expression expression})\n"
    "  (unless (nil? gesture) (put body :gesture gesture))\n"
    "  (def handle ((send-command tab :browser [0 0] :evaluate-on-frame body) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn get-matched-styles\n"
    "  \"(browser/get-matched-styles tab selector)\n"
    "\n"
    "Returns the handle the CSS rules that match the first element selector finds are read under. Needs browser debug.\"\n"
    "  [tab selector]\n"
    "  (def handle ((send-command tab :browser [0 0] :get-matched-styles {:selector selector}) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn start-profile\n"
    "  \"(browser/start-profile tab duration-ms)\n"
    "\n"
    "Profiles the page of a tab this script opened for duration-ms milliseconds, at most 5000, and returns the handle the profile is read under. A profile past 8 MiB is refused. Needs browser debug.\"\n"
    "  [tab duration-ms]\n"
    "  (def handle ((send-command tab :browser [0 0] :start-profile {:duration-ms duration-ms}) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn stop-profile\n"
    "  \"(browser/stop-profile tab)\n"
    "\n"
    "Ends a running profile early. Its result still arrives under its handle. Needs browser debug.\"\n"
    "  [tab]\n"
    "  (send-command tab :browser [0 0] :stop-profile {}))\n"
    "\n"
    "(defn take-heap-snapshot\n"
    "  \"(browser/take-heap-snapshot tab)\n"
    "\n"
    "Would take a heap snapshot. This build refuses it as :unsupported-capability, naming browser/heap-snapshot. Needs browser debug.\"\n"
    "  [tab]\n"
    "  (send-command tab :browser [0 0] :take-heap-snapshot {}))\n"
    "\n"
    "(defn await-debug-result\n"
    "  \"(browser/await-debug-result reader handle deadline &named :on-dialog :on-drop)\n"
    "\n"
    "Like await-result for the handle evaluate-on-frame, get-matched-styles, or start-profile made, and returns the result's raw bytes as a string, which hold JSON. It waits for a debugger event with :state \\\"result\\\", so a controller without browser debug raises a :hidden-kind failure at once.\"\n"
    "  [reader handle deadline &named on-dialog on-drop]\n"
    "  (await-handle reader handle deadline on-dialog on-drop \"debugger\" :debug identity))\n"
    "\n"
    "(defn watch-raw\n"
    "  \"(browser/watch-raw tab &opt enabled)\n"
    "\n"
    "Starts, or with false stops, raw inspector protocol access to a tab this script opened, and returns {:watching b}. It opens a hidden Web Inspector on the tab, so the page's context menu offers Inspect Element until it ends. A record with :state \\\"ready\\\" in next-raw-events says calls work. Stopping releases the objects the raw calls made and discards the raw events. Needs browser inspector raw.\"\n"
    "  [tab &opt enabled]\n"
    "  (send-command tab :browser [0 0] :watch-raw (if (nil? enabled) {} {:enabled enabled})))\n"
    "\n"
    "(defn raw-subscribe\n"
    "  \"(browser/raw-subscribe tab events)\n"
    "\n"
    "Replaces the raw event subscriptions of a tab with events, at most 32 strings such as \\\"Console.messageAdded\\\". A record with :state \\\"subscribed\\\" says the list is in force. Needs browser inspector raw.\"\n"
    "  [tab events]\n"
    "  (send-command tab :browser [0 0] :raw-subscribe {:events (map string events)}))\n"
    "\n"
    "(defn send-raw\n"
    "  \"(browser/send-raw tab method &named :params :worker)\n"
    "\n"
    "Sends one inspector protocol command of uniterm's admitted table to a tab this script opened, or to one of its live dedicated workers named by :worker, and returns the handle the reply is read under. A command outside the table is refused before anything is sent. A call that runs code or changes the page needs browser script as well, and makes the tab count as scripted. Pass the handle to await-raw-result. Needs browser inspector raw.\"\n"
    "  [tab method &named params worker]\n"
    "  (def body @{:method (string method)})\n"
    "  (unless (nil? params) (put body :params params))\n"
    "  (unless (nil? worker) (put body :worker worker))\n"
    "  (def handle ((send-command tab :browser [0 0] :send-raw body) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn next-raw-events\n"
    "  \"(browser/next-raw-events tab &named :cursor :generation :timeout-ms)\n"
    "\n"
    "Returns the raw records after :cursor, the new :cursor, the ring's :generation, and the :dropped counts since the session began. With no :cursor it answers at once with the newest position. Needs browser inspector raw.\"\n"
    "  [tab &named cursor generation timeout-ms]\n"
    "  (def body @{})\n"
    "  (unless (nil? cursor) (put body :cursor cursor))\n"
    "  (unless (nil? generation) (put body :generation generation))\n"
    "  (unless (nil? timeout-ms) (put body :timeout-ms timeout-ms))\n"
    "  (send-command tab :browser [0 0] :next-raw-events body))\n"
    "\n"
    "(defn- raw-ready? [tab handle]\n"
    "  (not ((send-command tab :browser [0 0] :read-result {:handle handle :offset 0}) :pending)))\n"
    "\n"
    "(defn await-raw-result\n"
    "  \"(browser/await-raw-result tab handle deadline)\n"
    "\n"
    "Waits up to deadline milliseconds for the reply behind a handle that send-raw made, and returns its raw bytes as a string, which hold JSON. The handle is discarded on every way out. A reply that was refused raises a :raw failure that carries the :error. A deadline that passes raises a :timeout failure.\"\n"
    "  [tab handle deadline]\n"
    "  (defer (do (unguard-handle handle) (discard tab handle))\n"
    "    (def limit (+ (os/clock) (/ deadline 1000)))\n"
    "    (var cursor ((send-command tab :browser [0 0] :next-raw-events {}) :cursor))\n"
    "    (while (not (raw-ready? tab handle))\n"
    "      (def left (millis-left limit))\n"
    "      (when (<= left 0) (failure :timeout (string \"no raw result came in \" deadline \" ms\")))\n"
    "      (def got (send-command tab :browser [0 0] :next-raw-events\n"
    "                             {:cursor cursor :timeout-ms (min longest-wait left)}))\n"
    "      (set cursor (got :cursor)))\n"
    "    (read-whole tab handle :raw)))\n"
    "\n"
    "(defn run-gesture-script\n"
    "  \"(browser/run-gesture-script tab source &named :world)\n"
    "\n"
    "Runs JavaScript in the main frame of a tab this script opened, as if the user's own click had started it, and returns the handle the result is read under. The page sees user activation. The source is the body of a synchronous function, so a promise is not awaited. :world is :isolated, the default, or :page. Pass the handle to await-result. Needs browser script and browser input.\"\n"
    "  [tab source &named world]\n"
    "  (def body @{:source source})\n"
    "  (when world (put body :world world))\n"
    "  (def handle ((send-command tab :browser [0 0] :run-gesture-script body) :handle))\n"
    "  (guard-handle tab handle)\n"
    "  handle)\n"
    "\n"
    "(defn set-device-scale\n"
    "  \"(browser/set-device-scale tab scale)\n"
    "\n"
    "Sets the device scale a tab this script opened reports to its page, from 0.5 to 4, and returns {:scale n}. A scale of 0 clears it. It reaches only this tab, ends with the run, and is never saved. Needs browser emulation.\"\n"
    "  [tab scale]\n"
    "  (send-command tab :browser [0 0] :set-device-scale {:scale scale}))\n"
    "\n"
    "(defn set-timezone\n"
    "  \"(browser/set-timezone tab zone)\n"
    "\n"
    "Would set the timezone a tab this script opened reports. This build refuses the call as unsupported, since the process-pool route failed its test and the protocol route was not tried. Needs browser emulation.\"\n"
    "  [tab zone]\n"
    "  (send-command tab :browser [0 0] :set-timezone {:zone zone}))\n"
    "\n"
    "(defn page-settings\n"
    "  \"(browser/page-settings tab &named :user-agent :zoom :print-media)\n"
    "\n"
    "Changes how a tab this script opened identifies itself and renders, and returns the settings now in force as {:user-agent s :zoom n :print-media b}. Name at least one. An empty :user-agent restores the browser's own. :zoom runs from 0.25 to 5. The settings last until the run ends, and apply to loads that start after the call. Needs browser navigation.\"\n"
    "  [tab &named user-agent zoom print-media]\n"
    "  (def body @{})\n"
    "  (unless (nil? user-agent) (put body :user-agent user-agent))\n"
    "  (unless (nil? zoom) (put body :zoom zoom))\n"
    "  (unless (nil? print-media) (put body :print-media print-media))\n"
    "  (send-command tab :browser [0 0] :set-page-settings body))\n"
    "\n"
    "(defn save-tabs\n"
    "  \"(browser/save-tabs pane)\n"
    "\n"
    "Shows the user's Save Tabs As panel for a browser pane, and returns the handle the save's outcome is read under, once the panel shows. The user picks the file and the format, and every tab of the pane is saved. Needs pane control alone, and spends one questions turn. Pass the handle to wait-save, and free it with discard-save.\"\n"
    "  [pane]\n"
    "  ((send-command pane :browser [0 0] :save-tabs {}) :handle))\n"
    "\n"
    "(defn wait-save\n"
    "  \"(browser/wait-save pane handle)\n"
    "\n"
    "Waits until a save-tabs handle settles, and returns {:outcome \\\"saved\\\" :path p}, {:outcome \\\"cancelled\\\"}, or {:outcome \\\"failed\\\" :message m}. A second call returns the same. A save that ends first, as when the run ends or the pane closes, raises an :ended failure, which never says the save was undone.\"\n"
    "  [pane handle]\n"
    "  (send-command pane :browser [0 0] :wait-save {:handle handle}))\n"
    "\n"
    "(defn discard-save\n"
    "  \"(browser/discard-save pane handle)\n"
    "\n"
    "Frees a save-tabs handle. A panel still up is dismissed, and nothing is written.\"\n"
    "  [pane handle]\n"
    "  (send-command pane :browser [0 0] :discard-save {:handle handle}))\n"
    "\n"
    "\n";

/*
 * The canvas diagram helpers, which `(import uniterm/canvas)` finds as a built-in module. Like the
 * browser helpers, the source runs in a scope that sees the core environment and `send-command`,
 * plus `json-size` and the bounds the header defines. No import or binding exposes either to a
 * script.
 *
 * A diagram keeps a model of its nodes and connectors. Each call sends what changed since the last
 * commit, then one commit.
 *
 * A diagram whose scene may differ from its model redraws whole: a clear, then every shape, in one
 * commit. A new diagram is one, and so is one whose last call failed.
 *
 * Ids the module makes start with `~`, which ids a script passes may not, so the two never
 * collide.
 *
 * The layered layout's source is in uniterm_canvas_layout.c. It runs in the same scope first, and
 * a flush calls it when the script asked for a layout.
 *
 * The module's state lives as long as the module, which a REPL keeps across forms.
 */
static const char *const canvas_helper_names[] = {
    "diagram",     "node",       "connect", "update-node", "move-node", "remove-node",
    "disconnect", "batch",      "graph",   "box",         "revision",  "layout"};

static const char canvas_helper_source[] =
    "(def- state @{:next 0 :current @{}})\n"
    "(def- tag @{})\n"
    "(def- batch-key :uniterm/canvas-batch)\n"
    "(def- node-layer \"nodes\")\n"
    "(def- edge-layer \"edges\")\n"
    "(def- node-options [:label :at :size :shape :style :font :padding :corner-radius])\n"
    "(def- edge-options [:label :font :style :start-marker :end-marker :waypoints])\n"
    "(def- staging-margin 65536)\n"
    "(def- bounds-chunk 256)\n"
    "(def- point-bytes 24)\n"
    "(def- spacing-bound 10000)\n"
    "(def- layout-advice \"Lay the diagram out in parts, as smaller diagrams\")\n"
    "\n"
    "(defn- failure [kind message]\n"
    "  (error {:kind kind :message message}))\n"
    "\n"
    "(def- add-wrapper\n"
    "  (max (json-size {:layer node-layer :shapes []}) (json-size {:layer edge-layer :shapes []})))\n"
    "\n"
    "(defn- fresh [prefix]\n"
    "  (put state :next (+ 1 (state :next)))\n"
    "  [(string \"~\" prefix (state :next)) (state :next)])\n"
    "\n"
    "(defn- current [d]\n"
    "  (unless (and (table? d) (= (get d :tag) tag))\n"
    "    (failure :bad-argument \"expected a diagram that canvas/diagram made\"))\n"
    "  (unless (= (get (state :current) (d :pane)) d)\n"
    "    (failure :superseded\n"
    "             \"a later canvas/diagram call on this pane replaced this diagram, so it draws no more. Draw with the newer one\")))\n"
    "\n"
    "(defn- text-id [id what]\n"
    "  (unless (bytes? id) (failure :bad-argument (string what \" must be a string or a keyword\")))\n"
    "  (def text (string id))\n"
    "  (when (empty? text) (failure :bad-argument (string what \" is empty\")))\n"
    "  text)\n"
    "\n"
    "(defn- known-id [d id what]\n"
    "  (def text (text-id id what))\n"
    "  (when (and (string/has-prefix? \"~\" text) (nil? (get (d :items) text)))\n"
    "    (failure :bad-argument\n"
    "             (string what \" \" text \" starts with ~, which only the ids this diagram made may. \"\n"
    "                     \"A shape added by hand takes an id that starts with any other character\")))\n"
    "  text)\n"
    "\n"
    "(defn- item-of [d id kind]\n"
    "  (def what (if (= kind :node) \"the node\" \"the connector\"))\n"
    "  (def text (known-id d id what))\n"
    "  (def item (get (d :items) text))\n"
    "  (unless (and item (= (item :kind) kind))\n"
    "    (failure :not-found (string \"this diagram made no \" (string/slice what 4) \" \" text)))\n"
    "  text)\n"
    "\n"
    "(defn- check-options [options allowed what]\n"
    "  (unless (dictionary? options)\n"
    "    (failure :bad-argument (string what \" must be a struct or a table\")))\n"
    "  (eachk key options\n"
    "    (unless (index-of key allowed)\n"
    "      (failure :bad-argument (string what \" has no option \" key)))))\n"
    "\n"
    "(defn- pair [value what]\n"
    "  (unless (and (indexed? value) (= (length value) 2) (number? (in value 0)) (number? (in value 1)))\n"
    "    (failure :bad-argument (string what \" must be two numbers, such as [10 20]\")))\n"
    "  (tuple (in value 0) (in value 1)))\n"
    "\n"
    "(defn- point [p]\n"
    "  {:x (in p 0) :y (in p 1)})\n"
    "\n"
    "(defn- frozen [spec key what]\n"
    "  (def value (spec key))\n"
    "  (unless (nil? value)\n"
    "    (unless (dictionary? value) (failure :bad-argument (string what \" must be a struct or a table\")))\n"
    "    (put spec key (freeze value))))\n"
    "\n"
    "(defn- numeric [spec key what]\n"
    "  (unless (or (nil? (spec key)) (number? (spec key)))\n"
    "    (failure :bad-argument (string what \" must be a number\"))))\n"
    "\n"
    "(defn- labelled [spec]\n"
    "  (def label (spec :label))\n"
    "  (unless (nil? label)\n"
    "    (unless (bytes? label) (failure :bad-argument \"a label must be a string\"))\n"
    "    (put spec :label (string label))))\n"
    "\n"
    "(defn- marker [value what]\n"
    "  (unless (and (bytes? value) (index-of (keyword value) [:none :arrow :dot]))\n"
    "    (failure :bad-argument (string what \" is :none, :arrow, or :dot\")))\n"
    "  (keyword value))\n"
    "\n"
    "(defn- node-spec [base options]\n"
    "  (def spec (merge base options))\n"
    "  (def kind (spec :shape))\n"
    "  (unless (and (bytes? kind) (index-of (keyword kind) [:rect :circle :ellipse]))\n"
    "    (failure :bad-argument \"a node's :shape is :rect, :circle, or :ellipse\"))\n"
    "  (put spec :shape (keyword kind))\n"
    "  (labelled spec)\n"
    "  (put spec :at (pair (spec :at) \"a node's :at\"))\n"
    "  (unless (nil? (spec :size)) (put spec :size (pair (spec :size) \"a node's :size\")))\n"
    "  (frozen spec :style \"a node's :style\")\n"
    "  (frozen spec :font \"a node's :font\")\n"
    "  (numeric spec :padding \"a node's :padding\")\n"
    "  (numeric spec :corner-radius \"a node's :corner-radius\")\n"
    "  (when (and (spec :corner-radius) (not= (spec :shape) :rect))\n"
    "    (failure :bad-argument \"only a :rect node takes a :corner-radius\"))\n"
    "  (table/to-struct spec))\n"
    "\n"
    "(defn- node-shape [id spec]\n"
    "  (def at (spec :at))\n"
    "  (def size (spec :size))\n"
    "  (def label (spec :label))\n"
    "  (when (and (nil? size) (nil? label))\n"
    "    (failure :bad-argument (string \"the node \" id \" needs a :size, or a label to fit itself to\")))\n"
    "  (def fields @{:type (string (spec :shape)) :id id})\n"
    "  (unless (nil? label)\n"
    "    (def text @{:text label})\n"
    "    (unless (nil? (spec :font)) (put text :font (spec :font)))\n"
    "    (unless (nil? (spec :padding)) (put text :padding (spec :padding)))\n"
    "    (when (nil? size) (put text :fit true))\n"
    "    (put fields :label (table/to-struct text)))\n"
    "  (case (spec :shape)\n"
    "    :rect (do\n"
    "            (put fields :origin (point at))\n"
    "            (unless (nil? size) (put fields :size {:width (in size 0) :height (in size 1)}))\n"
    "            (unless (nil? (spec :corner-radius)) (put fields :corner-radius (spec :corner-radius))))\n"
    "    :circle (do\n"
    "              (put fields :center (point at))\n"
    "              (unless (nil? size) (put fields :radius (/ (max (in size 0) (in size 1)) 2))))\n"
    "    (do\n"
    "      (put fields :center (point at))\n"
    "      (unless (nil? size)\n"
    "        (put fields :radius-x (/ (in size 0) 2))\n"
    "        (put fields :radius-y (/ (in size 1) 2)))))\n"
    "  (unless (nil? (spec :style)) (put fields :style (spec :style)))\n"
    "  (table/to-struct fields))\n"
    "\n"
    "(defn- edge-spec [base options]\n"
    "  (def spec (merge base options))\n"
    "  (labelled spec)\n"
    "  (put spec :end-marker (marker (spec :end-marker) \"a connector's :end-marker\"))\n"
    "  (unless (nil? (spec :start-marker))\n"
    "    (put spec :start-marker (marker (spec :start-marker) \"a connector's :start-marker\")))\n"
    "  (frozen spec :style \"a connector's :style\")\n"
    "  (frozen spec :font \"a connector's :font\")\n"
    "  (def waypoints (spec :waypoints))\n"
    "  (unless (nil? waypoints)\n"
    "    (unless (indexed? waypoints)\n"
    "      (failure :bad-argument \"a connector's :waypoints must be a list of points such as [[10 20]]\"))\n"
    "    (put spec :waypoints (tuple ;(map |(pair $ \"a waypoint\") waypoints))))\n"
    "  (table/to-struct spec))\n"
    "\n"
    "(defn- edge-shape [id spec]\n"
    "  (def fields @{:type \"connector\" :id id :from (spec :from) :to (spec :to)\n"
    "                :end-marker (string (spec :end-marker))})\n"
    "  (unless (nil? (spec :start-marker)) (put fields :start-marker (string (spec :start-marker))))\n"
    "  (unless (nil? (spec :label))\n"
    "    (put fields :label (if (nil? (spec :font))\n"
    "                         {:text (spec :label)}\n"
    "                         {:text (spec :label) :font (spec :font)})))\n"
    "  (unless (nil? (spec :waypoints)) (put fields :waypoints (tuple ;(map point (spec :waypoints)))))\n"
    "  (unless (nil? (spec :style)) (put fields :style (spec :style)))\n"
    "  (table/to-struct fields))\n"
    "\n"
    "# Checks the shape before the model holds it: it must be data the bridge writes, and fit one\n"
    "# command with room for the add around it.\n"
    "(defn- put-item [d id kind order spec &opt advice]\n"
    "  (def shape (if (= kind :node) (node-shape id spec) (edge-shape id spec)))\n"
    "  (def what (if (= kind :node) \"the node \" \"the connector \"))\n"
    "  (def [ok bytes] (protect (json-size shape)))\n"
    "  (unless ok (failure :bad-argument (string what id \" cannot be sent: \" bytes)))\n"
    "  (when (> (+ bytes add-wrapper) command-bound)\n"
    "    (failure :bad-argument\n"
    "             (string what id \" would be \" bytes \" bytes as JSON. One command carries at most \"\n"
    "                     command-bound \" bytes, so it cannot be sent. \" (or advice \"Shorten its label\"))))\n"
    "  (put (d :items) id {:id id :kind kind :seq order :spec spec :shape shape :bytes bytes})\n"
    "  (put (d :dirty) id true))\n"
    "\n"
    "(defn- link [d end edge]\n"
    "  (def at (d :edges-at))\n"
    "  (when (nil? (at end)) (put at end @{}))\n"
    "  (put (at end) edge true))\n"
    "\n"
    "(defn- unlink [d end edge]\n"
    "  (def edges ((d :edges-at) end))\n"
    "  (unless (nil? edges)\n"
    "    (put edges edge nil)\n"
    "    (when (empty? edges) (put (d :edges-at) end nil))))\n"
    "\n"
    "(defn- drop-item [d id]\n"
    "  (put (d :items) id nil)\n"
    "  (put (d :dirty) id true))\n"
    "\n"
    "(defn- drop-edge [d edge]\n"
    "  (def spec ((get (d :items) edge) :spec))\n"
    "  (unlink d (spec :from) edge)\n"
    "  (unlink d (spec :to) edge)\n"
    "  (drop-item d edge))\n"
    "\n"
    "(defn- add-node [d options]\n"
    "  (check-options options node-options \"a node\")\n"
    "  (def [id order] (fresh \"n\"))\n"
    "  (put-item d id :node order (node-spec {:shape :rect :at [0 0]} options))\n"
    "  id)\n"
    "\n"
    "(defn- change-node [d id options]\n"
    "  (def id (item-of d id :node))\n"
    "  (def item (get (d :items) id))\n"
    "  (put-item d id :node (item :seq) (node-spec (item :spec) options))\n"
    "  id)\n"
    "\n"
    "(defn- endpoint [d id]\n"
    "  (def text (known-id d id \"the shape\"))\n"
    "  (def item (get (d :items) text))\n"
    "  (when (and item (= (item :kind) :edge))\n"
    "    (failure :bad-argument\n"
    "             (string \"the connector \" text \" cannot be an end of another connector. A connector joins two shapes that are not connectors\")))\n"
    "  text)\n"
    "\n"
    "(defn- add-edge [d from to options]\n"
    "  (check-options options edge-options \"a connector\")\n"
    "  (def from (endpoint d from))\n"
    "  (def to (endpoint d to))\n"
    "  (def [id order] (fresh \"e\"))\n"
    "  (put-item d id :edge order (edge-spec {:end-marker :arrow} (merge options {:from from :to to})))\n"
    "  (link d from id)\n"
    "  (link d to id)\n"
    "  id)\n"
    "\n"
    "(defn- send [d command arguments]\n"
    "  (def reply (send-command (d :pane) :canvas [0 0] command arguments))\n"
    "  (when (nil? reply) (failure :interrupted \"the call was interrupted\"))\n"
    "  reply)\n"
    "\n"
    "# Sends entries, each a value and its bytes as JSON, in as few commands as fit the argument\n"
    "# bound and at most 4096 entries a command. The count is exact: the wrapper, each value, and a\n"
    "# comma between two values.\n"
    "(defn- send-chunked [d command extra list-key entries]\n"
    "  (def wrapper (json-size (merge extra {list-key []})))\n"
    "  (var chunk @[])\n"
    "  (var used wrapper)\n"
    "  (defn ship []\n"
    "    (send d command (merge extra {list-key chunk}))\n"
    "    (set chunk @[])\n"
    "    (set used wrapper))\n"
    "  (each [value bytes] entries\n"
    "    (def more (if (empty? chunk) bytes (+ bytes 1)))\n"
    "    (when (and (not (empty? chunk))\n"
    "               (or (> (+ used more) command-bound) (>= (length chunk) listed-bound)))\n"
    "      (ship))\n"
    "    (set used (+ used (if (empty? chunk) bytes (+ bytes 1))))\n"
    "    (array/push chunk value))\n"
    "  (unless (empty? chunk) (ship)))\n"
    "\n"
    "(defn- send-adds [d items]\n"
    "  (each [kind layer] [[:node node-layer] [:edge edge-layer]]\n"
    "    (def entries (seq [item :in items :when (= (item :kind) kind)] [(item :shape) (item :bytes)]))\n"
    "    (unless (empty? entries) (send-chunked d :add {:layer layer} :shapes entries))))\n"
    "\n"
    "# What sending ids would change, against sent, the shapes the canvas's staged scene holds.\n"
    "(defn- plan [d sent ids]\n"
    "  (def adds @[])\n"
    "  (def updates @[])\n"
    "  (def removes @[])\n"
    "  (each id ids\n"
    "    (def now (get (d :items) id))\n"
    "    (def was (get sent id))\n"
    "    (cond\n"
    "      (and now (nil? was)) (array/push adds now)\n"
    "      (and now (not= (now :shape) (was :shape))) (array/push updates now)\n"
    "      (and was (nil? now)) (array/push removes id)))\n"
    "  {:adds (sort-by |($ :seq) adds) :updates (sort-by |($ :seq) updates) :removes (sort removes)})\n"
    "\n"
    "(defn- plan-bytes [planned]\n"
    "  (var bytes 0)\n"
    "  (each item (planned :adds) (+= bytes (item :bytes)))\n"
    "  (each item (planned :updates) (+= bytes (item :bytes)))\n"
    "  (each id (planned :removes) (+= bytes (json-size id)))\n"
    "  bytes)\n"
    "\n"
    "(defn- send-plan [d sent planned]\n"
    "  (send-adds d (planned :adds))\n"
    "  (unless (empty? (planned :updates))\n"
    "    (send-chunked d :update {} :shapes (map |[($ :shape) ($ :bytes)] (planned :updates))))\n"
    "  (unless (empty? (planned :removes))\n"
    "    (send-chunked d :remove {} :ids (map |[$ (json-size $)] (planned :removes))))\n"
    "  (each item (planned :adds) (put sent (item :id) item))\n"
    "  (each item (planned :updates) (put sent (item :id) item))\n"
    "  (each id (planned :removes) (put sent id nil)))\n"
    "\n"
    "(defn- layout-options [direction rank-gap node-gap margin]\n"
    "  (def direction (if (nil? direction) :tb direction))\n"
    "  (unless (and (bytes? direction) (index-of (keyword direction) [:tb :lr]))\n"
    "    (failure :bad-argument \"a layout's :direction is :tb or :lr\"))\n"
    "  (defn amount [value fallback least what]\n"
    "    (def value (if (nil? value) fallback value))\n"
    "    (unless (and (number? value) (>= value least) (<= value spacing-bound))\n"
    "      (failure :bad-argument\n"
    "               (string \"a layout's \" what \" must be a number from \" least \" to \" spacing-bound)))\n"
    "    value)\n"
    "  {:direction (keyword direction)\n"
    "   :rank-gap (amount rank-gap 48 4 \":rank-gap\")\n"
    "   :node-gap (amount node-gap 32 4 \":node-gap\")\n"
    "   :margin (amount margin 20 0 \":margin\")})\n"
    "\n"
    "# The bytes a connector takes as JSON with an empty list of waypoints, so the list's key and\n"
    "# brackets count, and each bend point adds at most point-bytes to it.\n"
    "(defn- bare-bytes [item]\n"
    "  (def spec (merge (item :spec)))\n"
    "  (put spec :waypoints [])\n"
    "  (json-size (edge-shape (item :id) spec)))\n"
    "\n"
    "# Refuses a layout whose drawing must pass the canvas's largest coordinate, before anything is\n"
    "# sent.\n"
    "#\n"
    "# Ranking needs no sizes, so it has run. The gaps and the margin alone set a least size: each rank\n"
    "# past the first adds the rank gap and a unit, and each node past the first in a rank adds the node\n"
    "# gap and a unit. Node sizes only add to it, so a check after the placement catches the rest.\n"
    "(defn- check-layout-reach [ranked options]\n"
    "  (def rank (ranked :rank))\n"
    "  (def counts @{})\n"
    "  (each r rank (put counts r (+ 1 (get counts r 0))))\n"
    "  (def depth (length counts))\n"
    "  (def widest (max 0 ;(values counts)))\n"
    "  (def along (+ (* 2 (options :margin)) (* (max 0 (- depth 1)) (+ 1 (options :rank-gap)))))\n"
    "  (def across (+ (* 2 (options :margin)) (* (max 0 (- widest 1)) (+ 1 (options :node-gap)))))\n"
    "  (when (> (max along across) max-coordinate)\n"
    "    (failure :bad-argument\n"
    "             (string \"the layout would be at least \" (max along across) \" units long, with \" depth\n"
    "                     \" ranks and \" widest \" nodes in its widest rank, and a canvas coordinate is at most \"\n"
    "                     max-coordinate \". Nothing was sent. Use smaller gaps, or \" layout-advice))))\n"
    "\n"
    "# Refuses a layout whose bend points could pass a bound, before anything is sent.\n"
    "#\n"
    "# Ranking needs no sizes, so it has run. An edge takes at most two bend points for each rank it\n"
    "# spans, each at most point-bytes. Each node may go once before the bounds read and once after it.\n"
    "#\n"
    "# The canvas counts staged bytes its own way, so the bound keeps a margin, and the canvas's own\n"
    "# refusal still stands behind it.\n"
    "(defn- check-layout-size [d nodes edges ranked]\n"
    "  (def rank (ranked :rank))\n"
    "  (def laid @{})\n"
    "  (var total 0)\n"
    "  (var points 0)\n"
    "  (each item nodes\n"
    "    (put laid (item :id) true)\n"
    "    (+= total (* 2 (+ (item :bytes) 16))))\n"
    "  (eachp [e item] edges\n"
    "    (put laid (item :id) true)\n"
    "    (def edge (in (ranked :edges) e))\n"
    "    (def bends (if (nil? edge) 0 (* 2 (- (in rank (in edge 1)) (in rank (in edge 0))))))\n"
    "    (def bytes (+ (bare-bytes item) (* bends point-bytes)))\n"
    "    (+= points bends)\n"
    "    (+= total bytes)\n"
    "    (when (> (+ bytes add-wrapper) command-bound)\n"
    "      (failure :bad-argument\n"
    "               (string \"the layout could give the connector \" (item :id) \" \" bends\n"
    "                       \" bend points, which would make it about \" bytes \" bytes as JSON. \"\n"
    "                       \"One command carries at most \" command-bound \" bytes, so nothing was sent. \"\n"
    "                       layout-advice))))\n"
    "  (eachk id (d :dirty)\n"
    "    (unless (laid id)\n"
    "      (def item (get (d :items) id))\n"
    "      (+= total (if item (item :bytes) (json-size id)))))\n"
    "  (when (> total (- staging-bound staging-margin))\n"
    "    (failure :bad-argument\n"
    "             (string \"the layout could stage about \" total \" bytes, with up to \" points\n"
    "                     \" bend points, and the canvas stages at most \" staging-bound\n"
    "                     \" bytes, 1 MiB, before a commit. Nothing was sent. \" layout-advice))))\n"
    "\n"
    "# Each node's [width height], as the canvas's bounds read answers for the scene this flush\n"
    "# stages. A reply's size limit allows 256 boxes, so the read goes in chunks.\n"
    "(defn- read-sizes [d nodes]\n"
    "  (def sizes @[])\n"
    "  (var start 0)\n"
    "  (while (< start (length nodes))\n"
    "    (def chunk (map |($ :id) (array/slice nodes start (min (length nodes) (+ start bounds-chunk)))))\n"
    "    (each box ((send d :bounds {:ids chunk}) :bounds)\n"
    "      (array/push sizes [(box :width) (box :height)]))\n"
    "    (+= start bounds-chunk))\n"
    "  sizes)\n"
    "\n"
    "# Refuses a route that keeps more bend points than a connector takes.\n"
    "#\n"
    "# A route's points are known only once the nodes' sizes are read, and the canvas measures only\n"
    "# staged shapes. So the nodes are staged by now, the refusal leaves them staged, and the next call\n"
    "# redraws.\n"
    "(defn- check-routes [edges routes]\n"
    "  (eachp [e item] edges\n"
    "    (def kept (length (in routes e)))\n"
    "    (when (> kept max-waypoints)\n"
    "      (failure :bad-argument\n"
    "               (string \"the layout would give the connector \" (item :id) \" \" kept\n"
    "                       \" bend points, and a connector takes at most \" max-waypoints\n"
    "                       \" waypoints. Nothing it placed was sent. \" layout-advice)))))\n"
    "\n"
    "(defn- apply-layout [d nodes edges result]\n"
    "  (eachp [i item] nodes\n"
    "    (put-item d (item :id) :node (item :seq) (node-spec (item :spec) {:at (in (result :at) i)})))\n"
    "  (eachp [e item] edges\n"
    "    (def route (in (result :routes) e))\n"
    "    (def spec (merge (item :spec)))\n"
    "    (put spec :waypoints nil)\n"
    "    (put-item d (item :id) :edge (item :seq)\n"
    "              (edge-spec spec (if (empty? route) {} {:waypoints route})) layout-advice)))\n"
    "\n"
    "# A redraw clears the canvas, so a connector to a shape added by hand would name a shape the\n"
    "# commit lacks. It is refused here, by name, before anything is sent.\n"
    "(defn- check-redraw [d]\n"
    "  (eachp [id item] (d :items)\n"
    "    (when (= (item :kind) :edge)\n"
    "      (each end [((item :spec) :from) ((item :spec) :to)]\n"
    "        (when (nil? (get (d :items) end))\n"
    "          (failure :bad-argument\n"
    "                   (string \"the connector \" id \" joins \" end \", a shape this diagram did not make. \"\n"
    "                           \"This call redraws the whole diagram, which clears the canvas, so that \"\n"
    "                           \"shape would be gone. Disconnect \" id \", then draw again\")))))))\n"
    "\n"
    "(defn- stage-reset [d]\n"
    "  (send d :clear {})\n"
    "  (send d :set-extent {:width (d :width) :height (d :height)})\n"
    "  (unless (nil? (d :background)) (send d :set-background {:color (d :background)}))\n"
    "  (send d :set-layer-order {:layers [edge-layer node-layer]}))\n"
    "\n"
    "(defn- stage-redraw [d]\n"
    "  (stage-reset d)\n"
    "  (send-adds d (sort-by |($ :seq) (values (d :items)))))\n"
    "\n"
    "(defn- stage-diff [d]\n"
    "  (def sent (table/clone (d :synced)))\n"
    "  (send-plan d sent (plan d sent (keys (d :dirty)))))\n"
    "\n"
    "# The canvas clips what it draws to the extent, so a layout larger than the diagram's extent\n"
    "# grows it to hold the drawing.\n"
    "#\n"
    "# It never shrinks it. Later redraws keep the grown extent.\n"
    "(defn- grow-extent [d drawing]\n"
    "  (def width (max (d :width) (drawing :width)))\n"
    "  (def height (max (d :height) (drawing :height)))\n"
    "  (unless (and (= width (d :width)) (= height (d :height)))\n"
    "    (put d :width width)\n"
    "    (put d :height height)\n"
    "    (send d :set-extent {:width width :height height})))\n"
    "\n"
    "(defn- prepare-layout [d request]\n"
    "  (def nodes (sort-by |($ :seq) (seq [item :in (d :items) :when (= (item :kind) :node)] item)))\n"
    "  (def index @{})\n"
    "  (eachp [i item] nodes (put index (item :id) i))\n"
    "  (def edges\n"
    "    (sort-by |($ :seq)\n"
    "             (seq [item :in (d :items)\n"
    "                   :when (and (= (item :kind) :edge) (has-key? index ((item :spec) :from))\n"
    "                              (has-key? index ((item :spec) :to)))]\n"
    "               item)))\n"
    "  (def pairs (map |[(index (($ :spec) :from)) (index (($ :spec) :to))] edges))\n"
    "  (def ranked (layout-ranks (length nodes) pairs))\n"
    "  (check-layout-reach ranked request)\n"
    "  (check-layout-size d nodes edges ranked)\n"
    "  {:nodes nodes :edges edges :pairs pairs :ranked ranked})\n"
    "\n"
    "# A flush that lays the diagram out.\n"
    "#\n"
    "# The nodes go first, since a fitted node has no size until it is staged. Their bounds are read,\n"
    "# and the layout places them and routes the connectors between them. What that changed goes next,\n"
    "# against the shapes already sent.\n"
    "#\n"
    "# Connectors to shapes added by hand keep their own waypoints.\n"
    "(defn- stage-laid-out [d whole request prepared]\n"
    "  (def {:nodes nodes :edges edges :pairs pairs :ranked ranked} prepared)\n"
    "  (def sent (if whole @{} (table/clone (d :synced))))\n"
    "  (when whole (stage-reset d))\n"
    "  (def ahead (plan d sent (map |($ :id) nodes)))\n"
    "  (def staged (plan-bytes ahead))\n"
    "  (send-plan d sent ahead)\n"
    "  (if (empty? nodes)\n"
    "    (put d :laid-out {:ranks 0 :nodes 0 :bend-points 0 :width 0 :height 0})\n"
    "    (let [sizes (read-sizes d nodes)\n"
    "          centered (map |(not= (($ :spec) :shape) :rect) nodes)\n"
    "          result (layout-graph (length nodes) pairs sizes centered request ranked)]\n"
    "      (check-routes edges (result :routes))\n"
    "      (apply-layout d nodes edges result)\n"
    "      (put d :laid-out {:ranks (result :ranks) :nodes (length nodes) :bend-points (result :bends)\n"
    "                        :width (result :width) :height (result :height)})))\n"
    "  (def placed (plan d sent (if whole (keys (d :items)) (keys (d :dirty)))))\n"
    "  (def projected (+ staged (plan-bytes placed)))\n"
    "  (when (> projected (- staging-bound staging-margin))\n"
    "    (failure :bad-argument\n"
    "             (string \"the layout would stage \" projected \" bytes, with \"\n"
    "                     ((d :laid-out) :bend-points) \" bend points, and the canvas stages at most \"\n"
    "                     staging-bound \" bytes, 1 MiB, before a commit. Nothing it placed was sent. \"\n"
    "                     layout-advice)))\n"
    "  (def drawn (d :laid-out))\n"
    "  (when (> (max (drawn :width) (drawn :height)) max-coordinate)\n"
    "    (failure :bad-argument\n"
    "             (string \"the layout would be \" (drawn :width) \" by \" (drawn :height)\n"
    "                     \" units, and a canvas coordinate is at most \" max-coordinate\n"
    "                     \". Nothing it placed was sent. Use smaller nodes or gaps, or \" layout-advice)))\n"
    "  (grow-extent d drawn)\n"
    "  (send-plan d sent placed))\n"
    "\n"
    "# The commit half. Only an answered commit marks the scene as matching the model.\n"
    "(defn- commit-changes [d]\n"
    "  (def reply (send d :commit {}))\n"
    "  (put d :revision (reply :revision))\n"
    "  (put d :synced (table/clone (d :items)))\n"
    "  (put d :dirty @{})\n"
    "  (put d :unsynced false)\n"
    "  reply)\n"
    "\n"
    "# Sends what changed and commits it.\n"
    "#\n"
    "# A diagram whose scene may differ from its model redraws whole.\n"
    "#\n"
    "# A requested layout runs here, once, and the request ends with the flush. Its checks run before\n"
    "# anything is sent, so their refusal leaves the canvas in step with the model.\n"
    "(defn- flush [d]\n"
    "  (def whole (d :unsynced))\n"
    "  (when whole (check-redraw d))\n"
    "  (def request (d :layout))\n"
    "  (def prepared (when request (prepare-layout d request)))\n"
    "  (put d :unsynced true)\n"
    "  (cond\n"
    "    request (stage-laid-out d whole request prepared)\n"
    "    whole (stage-redraw d)\n"
    "    (stage-diff d))\n"
    "  (put d :layout nil)\n"
    "  (commit-changes d))\n"
    "\n"
    "(defn- snapshot [d]\n"
    "  @{:items (table/clone (d :items))\n"
    "    :dirty (table/clone (d :dirty))\n"
    "    :edges-at (tabseq [[end edges] :pairs (d :edges-at)] end (table/clone edges))\n"
    "    :width (d :width)\n"
    "    :height (d :height)\n"
    "    :layout (d :layout)})\n"
    "\n"
    "# A table holds no nil, so a layout request the call made is cleared by name.\n"
    "(defn- restore [d saved]\n"
    "  (eachp [key value] saved (put d key value))\n"
    "  (put d :layout (get saved :layout))\n"
    "  (put d :saved nil))\n"
    "\n"
    "# Runs f as one call, whose changes reach the canvas as one commit.\n"
    "#\n"
    "# When the call fails, the model goes back to how it was and the error is raised as it came.\n"
    "#\n"
    "# A call inside a batch of the same diagram only changes the model.\n"
    "#\n"
    "# A call that never finished leaves its snapshot behind. Ctrl-C does that, and so does a fiber\n"
    "# that yields inside a batch and is never resumed. The next call restores the snapshot and\n"
    "# redraws whole.\n"
    "(defn- change [d f]\n"
    "  (current d)\n"
    "  (if (= (dyn batch-key) d)\n"
    "    (f)\n"
    "    (do\n"
    "      (unless (nil? (d :saved))\n"
    "        (restore d (d :saved))\n"
    "        (put d :unsynced true))\n"
    "      (def saved (snapshot d))\n"
    "      (put d :saved saved)\n"
    "      (def result\n"
    "        (try\n"
    "          (with-dyns [batch-key d] (f))\n"
    "          ([err fiber] (restore d saved) (propagate err fiber))))\n"
    "      (try\n"
    "        (flush d)\n"
    "        ([err fiber] (restore d saved) (propagate err fiber)))\n"
    "      (put d :saved nil)\n"
    "      result)))\n"
    "\n"
    "(defn diagram\n"
    "  \"(canvas/diagram pane &named :width :height :background)\n"
    "\n"
    "Returns a new diagram on a canvas pane, and makes it the pane's diagram. An older diagram of the pane then raises a :superseded failure. Nothing is sent until the first drawing call, which redraws the pane whole: it clears the canvas, shapes added by hand included, sets the extent, and the background when given, and draws every shape, in one commit. :width and :height, 800 by 600 unless given, are the extent's least size: a layout whose drawing is larger grows the extent to hold it.\"\n"
    "  [pane &named width height background]\n"
    "  (when (nil? pane) (failure :bad-argument \"the pane is missing\"))\n"
    "  (unless (and (or (nil? width) (number? width)) (or (nil? height) (number? height)))\n"
    "    (failure :bad-argument \"the :width and :height must be numbers\"))\n"
    "  (unless (or (nil? background) (bytes? background))\n"
    "    (failure :bad-argument \"the :background must be a color such as :base or #ffffff\"))\n"
    "  (def d @{:tag tag :pane pane :width (or width 800) :height (or height 600)\n"
    "           :background (if (nil? background) nil (string background))\n"
    "           :items @{} :edges-at @{} :dirty @{} :synced @{} :unsynced true})\n"
    "  (put (state :current) pane d)\n"
    "  d)\n"
    "\n"
    "(defn node\n"
    "  \"(canvas/node d label &named :at :size :shape :style :font :padding :corner-radius)\n"
    "\n"
    "Draws a node and returns its id, which starts with ~n, in one commit. :shape is :rect, the default, :circle, or :ellipse. :at is [x y]: a rectangle's top-left corner, or a circle's or ellipse's center, and [0 0] unless given. :size is [width height]. With no :size the node fits itself to its label, with :padding around it. :style and :font are the canvas's own fields.\"\n"
    "  [d label &named at size shape style font padding corner-radius]\n"
    "  (change d (fn []\n"
    "              (add-node d {:label label :at at :size size :shape shape :style style :font font\n"
    "                           :padding padding :corner-radius corner-radius}))))\n"
    "\n"
    "(defn update-node\n"
    "  \"(canvas/update-node d id &named :label :at :size :shape :style :font :padding :corner-radius)\n"
    "\n"
    "Changes the named fields of a node this diagram made, keeps the rest, and commits. A fitted node refits to a new label. Its connectors follow it, and are not sent again. Returns the id.\"\n"
    "  [d id &named label at size shape style font padding corner-radius]\n"
    "  (change d (fn []\n"
    "              (change-node d id {:label label :at at :size size :shape shape :style style\n"
    "                                 :font font :padding padding :corner-radius corner-radius}))))\n"
    "\n"
    "(defn move-node\n"
    "  \"(canvas/move-node d id x y)\n"
    "\n"
    "Moves a node this diagram made to x and y, as :at places it, and commits. Its connectors follow it, and are not sent again. Returns the id.\"\n"
    "  [d id x y]\n"
    "  (change d (fn [] (change-node d id {:at [x y]}))))\n"
    "\n"
    "(defn connect\n"
    "  \"(canvas/connect d from to &named :label :font :style :start-marker :end-marker :waypoints)\n"
    "\n"
    "Draws a connector from one shape to another and returns its id, which starts with ~e, in one commit. Each end is a node this diagram made, or the id of a shape added by hand. An end that is a connector is refused. :end-marker is :arrow unless given, and each marker is :none, :arrow, or :dot. :waypoints is a list of [x y] points the line bends through. The connector follows either shape when it moves.\"\n"
    "  [d from to &named label font style start-marker end-marker waypoints]\n"
    "  (change d (fn []\n"
    "              (add-edge d from to {:label label :font font :style style :start-marker start-marker\n"
    "                                   :end-marker end-marker :waypoints waypoints}))))\n"
    "\n"
    "(defn remove-node\n"
    "  \"(canvas/remove-node d id)\n"
    "\n"
    "Removes a node this diagram made, and every connector that joins it, in one commit.\"\n"
    "  [d id]\n"
    "  (change d (fn []\n"
    "              (def id (item-of d id :node))\n"
    "              (each edge (keys (get (d :edges-at) id @{}))\n"
    "                (unless (nil? (get (d :items) edge)) (drop-edge d edge)))\n"
    "              (put (d :edges-at) id nil)\n"
    "              (drop-item d id)\n"
    "              nil)))\n"
    "\n"
    "(defn disconnect\n"
    "  \"(canvas/disconnect d id)\n"
    "\n"
    "Removes a connector this diagram made, in one commit.\"\n"
    "  [d id]\n"
    "  (change d (fn []\n"
    "              (drop-edge d (item-of d id :edge))\n"
    "              nil)))\n"
    "\n"
    "(defn batch\n"
    "  \"(canvas/batch d f)\n"
    "\n"
    "Calls f, and sends every change the diagram's calls in it make as one commit, then returns what f returned. When f raises, nothing is sent, the diagram is as it was before, and the error is raised as it came.\"\n"
    "  [d f]\n"
    "  (unless (or (function? f) (cfunction? f)) (failure :bad-argument \"canvas/batch takes a function\"))\n"
    "  (change d f))\n"
    "\n"
    "(defn graph\n"
    "  \"(canvas/graph d nodes edges)\n"
    "\n"
    "Draws many nodes and connectors in one commit. nodes is a list of structs, each with a :key and the options canvas/node takes, the label as :label. edges is a list of [from to] or [from to options], where an end is a key of nodes or an id. Returns {:nodes {key id} :edges [id ...]}.\"\n"
    "  [d nodes edges]\n"
    "  (unless (and (indexed? nodes) (indexed? edges))\n"
    "    (failure :bad-argument \"canvas/graph takes a list of nodes and a list of edges\"))\n"
    "  (change d (fn []\n"
    "              (def ids @{})\n"
    "              (each spec nodes\n"
    "                (unless (dictionary? spec) (failure :bad-argument \"each node of a graph must be a struct\"))\n"
    "                (def key (spec :key))\n"
    "                (when (nil? key) (failure :bad-argument \"each node of a graph needs a :key\"))\n"
    "                (when (has-key? ids key)\n"
    "                  (failure :bad-argument (string \"the graph names the key \" key \" twice\")))\n"
    "                (def options (merge spec))\n"
    "                (put options :key nil)\n"
    "                (put ids key (add-node d options)))\n"
    "              (def made @[])\n"
    "              (each edge edges\n"
    "                (unless (and (indexed? edge) (<= 2 (length edge) 3))\n"
    "                  (failure :bad-argument \"each edge of a graph is [from to] or [from to options]\"))\n"
    "                (def end |(get ids $ $))\n"
    "                (array/push made (add-edge d (end (in edge 0)) (end (in edge 1)) (get edge 2 {}))))\n"
    "              {:nodes (table/to-struct ids) :edges (tuple ;made)})))\n"
    "\n"
    "# A :refused read may be the canvas's one notice of a user's clear or a revoke, and an\n"
    "# interrupted one leaves the canvas unknown. Either may leave the canvas out of step with the\n"
    "# model, so the next call redraws. A read refused for a bad id changes nothing on the canvas.\n"
    "(defn box\n"
    "  \"(canvas/box d id)\n"
    "\n"
    "Reads a shape's box in scene units, as the canvas draws it: a struct with :id, :x, :y, :width, and :height, and :label for a label along the shape. It changes nothing. It reads the scene the last commit made, so inside a batch of the same diagram it is refused as :bad-argument, since the batch's changes are not on the canvas yet.\"\n"
    "  [d id]\n"
    "  (current d)\n"
    "  (when (= (dyn batch-key) d)\n"
    "    (failure :bad-argument\n"
    "             (string \"canvas/box cannot read inside a batch of the same diagram, since the batch's \"\n"
    "                     \"changes are not on the canvas until the batch ends. Read the box after the batch\")))\n"
    "  (def text (known-id d id \"the shape\"))\n"
    "  (try\n"
    "    (in ((send d :bounds {:ids [text]}) :bounds) 0)\n"
    "    ([err fiber]\n"
    "      (when (and (dictionary? err) (index-of (err :kind) [:refused :interrupted]))\n"
    "        (put d :unsynced true))\n"
    "      (propagate err fiber))))\n"
    "\n"
    "(defn revision\n"
    "  \"(canvas/revision d)\n"
    "\n"
    "Returns the revision of the diagram's last commit, or nil before its first.\"\n"
    "  [d]\n"
    "  (current d)\n"
    "  (d :revision))\n"
    "\n"
    "(defn layout\n"
    "  \"(canvas/layout d &named :direction :rank-gap :node-gap :margin)\n"
    "\n"
    "Places the diagram's nodes in ranks, using each node's size as the canvas measures it, and routes each connector between two of them through bend points, so an edge that skips ranks passes no node. It commits once. :direction is :tb, top to bottom and the default, or :lr, left to right. :rank-gap is the space between ranks, 48 unless given. :node-gap is the space between nodes in a rank, 32 unless given. :margin is the space around the drawing, 20 unless given. The placement happens once: a node drawn later goes where its :at puts it. A connector to a shape added by hand keeps its own waypoints, and a loop to itself gets none. When the drawing is larger than the diagram's extent, the extent grows to hold it, and never shrinks. Returns {:ranks :nodes :bend-points :width :height}, the last two the drawing's size, or nil inside a batch of the same diagram, where the layout runs when the batch ends. A layout whose bend points could pass the canvas's 1 MiB staging bound is refused as :bad-argument before anything is sent. A layout that would give one connector more than 256 bend points, the most a connector takes, is refused as :bad-argument once the nodes' sizes are read, before any placement is sent, and the next call redraws.\"\n"
    "  [d &named direction rank-gap node-gap margin]\n"
    "  (def options (layout-options direction rank-gap node-gap margin))\n"
    "  (def inside (= (dyn batch-key) d))\n"
    "  (change d (fn [] (put d :layout options) nil))\n"
    "  (if inside nil (d :laid-out)))\n"
    "\n";

static void register_canvas_module(JanetTable *env, JanetTable *uniterm_module) {
    JanetTable *module = janet_table(0);
    JanetTable *scope = janet_table(0);
    Janet ignored;

    janet_gcroot(janet_wrap_table(module));
    janet_gcroot(janet_wrap_table(scope));

    scope->proto = env;
    janet_table_put(scope, janet_csymbolv("send-command"),
                    janet_table_get(uniterm_module, janet_csymbolv("send-command")));
    janet_cfuns(scope, NULL, canvas_internal_cfuns);

    /* The module's bounds come from the header, not from literals in its source. */
    janet_def(scope, "command-bound", janet_wrap_integer(UNITERM_JANET_MAX_COMMAND_ARGUMENT_BYTES),
              NULL);
    janet_def(scope, "staging-bound", janet_wrap_integer(UNITERM_JANET_CANVAS_MAX_STAGED_BYTES),
              NULL);
    janet_def(scope, "listed-bound", janet_wrap_integer(UNITERM_JANET_CANVAS_MAX_LISTED), NULL);
    janet_def(scope, "max-coordinate", janet_wrap_integer(UNITERM_JANET_CANVAS_MAX_COORDINATE),
              NULL);
    janet_def(scope, "max-waypoints", janet_wrap_integer(UNITERM_JANET_CANVAS_MAX_WAYPOINTS), NULL);

    if (helper_gc_stress) janet_collect();

    if (janet_dostring(scope, uniterm_canvas_layout_source, "uniterm-canvas-layout", &ignored) !=
        0) {
        janet_gcunroot(janet_wrap_table(scope));
        janet_gcunroot(janet_wrap_table(module));
        janet_panic("the uniterm/canvas module's layout did not install");
    }

    if (helper_gc_stress) janet_collect();

    if (janet_dostring(scope, canvas_helper_source, "uniterm-canvas-module", &ignored) != 0) {
        janet_gcunroot(janet_wrap_table(scope));
        janet_gcunroot(janet_wrap_table(module));
        janet_panic("the uniterm/canvas module's helpers did not install");
    }

    for (size_t index = 0; index < sizeof(canvas_helper_names) / sizeof(canvas_helper_names[0]);
         index++) {
        Janet name = janet_csymbolv(canvas_helper_names[index]);

        janet_table_put(module, name, janet_table_get(scope, name));
    }

    Janet cache_binding = janet_table_get(env, janet_csymbolv("module/cache"));
    Janet cache_value = janet_table_get(janet_unwrap_table(cache_binding), janet_ckeywordv("value"));

    janet_table_put(janet_unwrap_table(cache_value), janet_cstringv("uniterm/canvas"),
                    janet_wrap_table(module));
    janet_gcunroot(janet_wrap_table(scope));
    janet_gcunroot(janet_wrap_table(module));
}

static void register_browser_module(JanetTable *env, JanetTable *uniterm_module) {
    JanetTable *module = janet_table(0);
    JanetTable *scope = janet_table(0);
    Janet ignored;

    janet_gcroot(janet_wrap_table(module));
    janet_gcroot(janet_wrap_table(scope));

    scope->proto = env;
    janet_table_put(scope, janet_csymbolv("send-command"),
                    janet_table_get(uniterm_module, janet_csymbolv("send-command")));
    janet_cfuns(scope, NULL, browser_internal_cfuns);

    if (helper_gc_stress) janet_collect();

    if (janet_dostring(scope, browser_helper_source, "uniterm-browser-module", &ignored) != 0) {
        janet_gcunroot(janet_wrap_table(scope));
        janet_gcunroot(janet_wrap_table(module));
        janet_panic("the uniterm/browser module's helpers did not install");
    }

    for (size_t index = 0; index < sizeof(browser_helper_names) / sizeof(browser_helper_names[0]);
         index++) {
        Janet name = janet_csymbolv(browser_helper_names[index]);

        janet_table_put(module, name, janet_table_get(scope, name));
    }

    Janet cache_binding = janet_table_get(env, janet_csymbolv("module/cache"));
    Janet cache_value = janet_table_get(janet_unwrap_table(cache_binding), janet_ckeywordv("value"));

    janet_table_put(janet_unwrap_table(cache_value), janet_cstringv("uniterm/browser"),
                    janet_wrap_table(module));
    janet_gcunroot(janet_wrap_table(scope));
    janet_gcunroot(janet_wrap_table(module));
}

/*
 * Makes `(import uniterm)` find the module without a file. Janet's import checks the module cache
 * before it looks for a path, so a table placed there is the module.
 */
static void register_module(JanetTable *env) {
    JanetTable *module = janet_table(0);

    janet_gcroot(janet_wrap_table(module));
    janet_cfuns(module, "uniterm", uniterm_cfuns);
    register_helpers(env, module);

    Janet cache_binding = janet_table_get(env, janet_csymbolv("module/cache"));
    Janet cache_value = janet_table_get(janet_unwrap_table(cache_binding), janet_ckeywordv("value"));

    janet_table_put(janet_unwrap_table(cache_value), janet_cstringv("uniterm"),
                    janet_wrap_table(module));

    register_browser_module(env, module);
    register_canvas_module(env, module);

    janet_gcunroot(janet_wrap_table(module));
}

static void fill_failure(uniterm_script_failure *failure, int32_t line, int32_t column,
                         const char *message) {
    failure->line = line;
    failure->column = column;

    strncpy(failure->message, message, sizeof(failure->message) - 1);
    failure->message[sizeof(failure->message) - 1] = '\0';
}

/*
 * Describes a value that Janet raised, for the message. Turning a value into text can raise too,
 * so it runs under its own boundary and falls back to a fixed message.
 */
static void describe_value(Janet value, int32_t line, int32_t column,
                           uniterm_script_failure *failure) {
    JanetTryState state;

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        fill_failure(failure, line, column, (const char *)janet_to_string(value));
        janet_restore(&state);
    } else {
        janet_restore(&state);
        fill_failure(failure, line, column, "Janet raised an error that could not be described");
    }
}

/*
 * The innermost Janet frame that has a source position. A frame in a C function has none, so the
 * walk goes on to the caller.
 */
static int runtime_position(JanetFiber *fiber, int32_t *line, int32_t *column) {
    while (fiber->child != NULL) fiber = fiber->child;

    int32_t index = fiber->frame;

    while (index > 0) {
        JanetStackFrame *frame = (JanetStackFrame *)(fiber->data + index - JANET_FRAME_SIZE);
        index = frame->prevframe;

        if (frame->func == NULL || frame->pc == NULL) continue;

        JanetFuncDef *def = frame->func->def;

        if (def->sourcemap == NULL) continue;

        int32_t offset = (int32_t)(frame->pc - def->bytecode);

        *line = def->sourcemap[offset].line;
        *column = def->sourcemap[offset].column;

        return 1;
    }

    return 0;
}

/*
 * Stopping a running form.
 *
 * One SIGINT handler serves a script run and the REPL. It raises Janet's interrupt only while a
 * form runs. A signal that arrives with nothing running would leave the interrupt counter raised
 * and stop the next form at its first instruction, so it does nothing then.
 *
 * Ctrl-C and the app's stop request meet here. The app's request arrives on the helper's reader
 * thread, which signals the VM's own thread with pthread_kill. The handler is then the only code
 * that raises the interrupt.
 *
 * The gate and the count are kept by one thread only when the process's other threads block
 * SIGINT. Both modes do that: the helper blocks it before it starts any other thread, and the VM
 * thread unblocks it once its handler is installed.
 *
 * The handler only touches atomics and calls write. When the event loop is waiting, it also posts
 * an empty event to the loop's self-pipe, which is a memset, an atomic increment, and a write.
 */
static JanetVM *interrupt_vm;
static pthread_t interrupt_thread;
static int interrupt_thread_set;
static int interrupt_evaluating;
static int interrupt_fired;
static int interrupt_hard;
static int interrupt_trace;
static int run_sigint_requested;
static int interrupt_released;
static int interrupt_in_loop;

/*
 * The empty callback gives the event loop something to run and then balance. A post with no
 * callback is never balanced, so the loop would count a listener forever and wait without a
 * timeout.
 */
static void interrupt_wake(JanetEVGenericMessage message) {
    (void)message;
}

static void interrupt_on_sigint(int signal_number) {
    (void)signal_number;

    int running = __atomic_load_n(&interrupt_evaluating, __ATOMIC_SEQ_CST);

    if (interrupt_trace) {
        static const char evaluating[] = "[sigint evaluating]\n";
        static const char idle[] = "[sigint idle]\n";
        ssize_t ignored = running ? write(STDERR_FILENO, evaluating, sizeof(evaluating) - 1)
                                  : write(STDERR_FILENO, idle, sizeof(idle) - 1);

        (void)ignored;
    }

    JanetVM *vm = __atomic_load_n(&interrupt_vm, __ATOMIC_SEQ_CST);

    if (vm == NULL || !running) return;

    int before = __atomic_fetch_add(&interrupt_fired, 1, __ATOMIC_SEQ_CST);

    janet_interpreter_interrupt(vm);

    if (__atomic_load_n(&interrupt_in_loop, __ATOMIC_SEQ_CST)) {
        JanetEVGenericMessage wake;

        memset(&wake, 0, sizeof(wake));
        janet_ev_post_event(vm, interrupt_wake, wake);
    }

    if (interrupt_hard && before >= 1) {
        static const char again[] = "uniterm: interrupted again, so uniterm ended the script\n";
        ssize_t ignored = write(STDERR_FILENO, again, sizeof(again) - 1);

        (void)ignored;
        _exit(UNITERM_JANET_EXIT_INTERRUPTED);
    }
}

/* Ends the window in which a signal interrupts, and balances every interrupt it raised. */
static int interrupt_settle(void) {
    __atomic_store_n(&interrupt_evaluating, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&interrupt_in_loop, 0, __ATOMIC_SEQ_CST);

    int fired = __atomic_exchange_n(&interrupt_fired, 0, __ATOMIC_SEQ_CST);

    JanetVM *vm = __atomic_load_n(&interrupt_vm, __ATOMIC_SEQ_CST);

    for (int index = interrupt_released; index < fired && vm != NULL; index++) {
        janet_interpreter_interrupt_handled(vm);
    }

    interrupt_released = 0;

    return fired;
}

/* Starts the window for the calling thread's VM. `hard` makes a second signal end the process. */
static void interrupt_attach(int hard) {
    interrupt_thread = pthread_self();
    interrupt_hard = hard;
    __atomic_store_n(&interrupt_vm, janet_local_vm(), __ATOMIC_SEQ_CST);

    __atomic_store_n(&interrupt_thread_set, 1, __ATOMIC_SEQ_CST);
}

/*
 * Ends the window and leaves the handler installed. A stop request or a SIGINT that arrives late,
 * after the form is over and while the helper is still shutting down, then finds a handler that
 * does nothing. Putting the old disposition back would let it hit the default action and kill the
 * process. The VM thread is the helper's main thread, so it outlives every late signal, and the
 * thread stays recorded for the same reason. The helper process ends right after.
 */
static void interrupt_detach(void) {
    interrupt_settle();
    __atomic_store_n(&interrupt_vm, NULL, __ATOMIC_SEQ_CST);
}

int uniterm_janet_interrupt_pending(void) {
    return __atomic_load_n(&interrupt_vm, __ATOMIC_SEQ_CST) != NULL
           && __atomic_load_n(&interrupt_fired, __ATOMIC_SEQ_CST) > 0;
}

void uniterm_janet_request_interrupt(void) {
    if (__atomic_load_n(&interrupt_thread_set, __ATOMIC_SEQ_CST)) {
        pthread_kill(interrupt_thread, SIGINT);
    }
}

void uniterm_janet_enable_run_sigint(void) {
    run_sigint_requested = 1;
}

void uniterm_janet_repl_trace_sigint(void) {
    interrupt_trace = 1;
}

/*
 * Running one top-level form to the end.
 *
 * A fiber that calls `ev/sleep` or another `ev/` function suspends with the event signal, and only
 * the event loop resumes it. The host runs the loop after each form until nothing is scheduled, so
 * every fiber the form started has ended before the next form begins. Nothing outlives its form,
 * which is what keeps the per-form guard bookkeeping meaningful.
 *
 * The form's thunk runs in a child fiber that catches errors, and a small driver fiber resumes it.
 * The event loop prints the error of any task fiber that ends in one. With the thunk as the task,
 * a failure after a wake would print a second report beside the host's own. With the driver as the
 * task, the error comes back as the driver's value, and the host reports it as it reports one
 * from a form that never waited.
 *
 * An interrupt abandons the form. The loop keeps Janet's own bookkeeping for every waiting fiber,
 * so each one is scheduled and then made stale. The loop pops the stale entry and settles its books
 * without running a line of the script.
 */
static Janet form_driver;
static Janet form_failed;

static void install_form_driver(JanetTable *core) {
    static const char source[] =
        "(fn [thunk env]\n"
        "  (def body (fiber/new thunk :e))\n"
        "  (fiber/setenv body env)\n"
        "  [body (resume body)])\n";
    Janet driver = janet_wrap_nil();

    if (janet_dostring(core, source, "uniterm-form-driver", &driver) != 0) {
        janet_panic("the form driver did not install");
    }

    janet_gcroot(driver);
    form_driver = driver;
}

static int interrupt_is_new(void) {
    return __atomic_load_n(&interrupt_fired, __ATOMIC_SEQ_CST) > interrupt_released;
}

/* Lowers Janet's interrupt count by the signals already seen, so the loop may run fibers again. */
static void interrupt_release(void) {
    int fired = __atomic_load_n(&interrupt_fired, __ATOMIC_SEQ_CST);
    JanetVM *vm = __atomic_load_n(&interrupt_vm, __ATOMIC_SEQ_CST);

    for (; interrupt_released < fired && vm != NULL; interrupt_released++) {
        janet_interpreter_interrupt_handled(vm);
    }
}

/*
 * Janet keeps a fiber's status in bits of its flags, and the macros that read and write them are
 * private to janet.c. These values match the vendored version, which janet.pin fixes.
 */
#define FIBER_STATUS_MASK 0x3F0000
#define FIBER_STATUS_OFFSET 16

/*
 * Makes the fiber and its children dead, so nothing can resume them. A deadline timer names the
 * fiber it watches, and Janet drops the timer once that fiber cannot resume.
 */
static void kill_fiber_chain(JanetFiber *fiber) {
    for (; fiber != NULL; fiber = fiber->child) {
        fiber->flags &= ~FIBER_STATUS_MASK;
        fiber->flags |= (int32_t)JANET_STATUS_DEAD << FIBER_STATUS_OFFSET;
    }
}

/*
 * Kills the fiber and takes it out of Janet's task table.
 *
 * Scheduling it and then moving its schedule count on makes every task and timer it has stale, so
 * the loop skips them. The loop drops a fiber from the table only after it resumes it, and it
 * never resumes a stale task. So the entry is removed here. The table is not a root for the
 * collector. An entry left behind would outlive its fiber, and the next interrupt reads every
 * entry.
 */
static void forget_fiber(JanetFiber *fiber) {
    janet_schedule(fiber, janet_wrap_nil());
    fiber->sched_id++;
    kill_fiber_chain(fiber);
    janet_ev_forget_task(fiber);
}

/* Stops a form that an interrupt cut short, and everything it started. */
static void abandon_form(JanetFiber *driver) {
    interrupt_release();

    Janet tasks = janet_unwrap_cfunction(janet_resolve_core("ev/all-tasks"))(0, NULL);

    janet_gcroot(tasks);

    JanetArray *array = janet_unwrap_array(tasks);

    for (int32_t index = 0; index < array->count; index++) {
        forget_fiber(janet_unwrap_fiber(array->data[index]));
    }

    forget_fiber(driver);
    janet_gcunroot(tasks);

    __atomic_store_n(&interrupt_in_loop, 1, __ATOMIC_SEQ_CST);

    while (!janet_loop_done() && !interrupt_is_new()) {
        JanetFiber *again = janet_loop1();

        if (again != NULL) forget_fiber(again);
    }

    __atomic_store_n(&interrupt_in_loop, 0, __ATOMIC_SEQ_CST);
    release_guards_if_interrupted();
}

/* Runs the event loop until nothing is scheduled. Returns 1 when an interrupt stops the wait. */
static int run_loop_to_idle(void) {
    __atomic_store_n(&interrupt_in_loop, 1, __ATOMIC_SEQ_CST);

    while (!janet_loop_done()) {
        JanetFiber *interrupted = janet_loop1();

        if (interrupted != NULL || interrupt_is_new()) {
            __atomic_store_n(&interrupt_in_loop, 0, __ATOMIC_SEQ_CST);

            return 1;
        }
    }

    __atomic_store_n(&interrupt_in_loop, 0, __ATOMIC_SEQ_CST);

    return 0;
}

/*
 * Waits for a form whose driver fiber is suspended on the event loop. Returns the signal the
 * driver ends with, or the interrupt signal when an interrupt stops the wait.
 */
static JanetSignal await_form(JanetFiber *driver, Janet *out) {
    if (run_loop_to_idle()) return JANET_SIGNAL_INTERRUPT;

    JanetFiberStatus status = janet_fiber_status(driver);

    if (status == JANET_STATUS_DEAD || status == JANET_STATUS_ERROR) {
        *out = driver->last_value;

        return status == JANET_STATUS_DEAD ? JANET_SIGNAL_OK : JANET_SIGNAL_ERROR;
    }

    driver->sched_id++;
    *out = janet_cstringv("the form waits on an event that nothing can deliver");

    return JANET_SIGNAL_ERROR;
}

/*
 * Runs a compiled form and waits for the fibers it started. The result is the signal Janet's own
 * resume would give. On an error, `failed` holds the fiber that raised it, for its position and
 * stack. It is NULL when the host itself ended the wait. The fiber stays rooted until the next run.
 */
static JanetSignal run_form(JanetTable *env, JanetFunction *thunk, JanetFiber **failed,
                            Janet *value) {
    Janet arguments[2] = {janet_wrap_function(thunk), janet_wrap_table(env)};
    JanetFiber *driver = janet_fiber(janet_unwrap_function(form_driver), 64, 2, arguments);
    Janet out = janet_wrap_nil();

    if (!janet_checktype(form_failed, JANET_NIL)) janet_gcunroot(form_failed);

    form_failed = janet_wrap_nil();
    *failed = NULL;
    driver->env = env;
    janet_gcroot(janet_wrap_fiber(driver));

    JanetSignal signal = janet_continue(driver, janet_wrap_nil(), &out);

    if (signal == JANET_SIGNAL_EVENT) {
        signal = await_form(driver, &out);
    } else if (signal != JANET_SIGNAL_INTERRUPT && !janet_loop_done() && run_loop_to_idle()) {
        signal = JANET_SIGNAL_INTERRUPT;
    }

    if (signal == JANET_SIGNAL_INTERRUPT) abandon_form(driver);

    if (signal == JANET_SIGNAL_OK) {
        const Janet *pair = janet_unwrap_tuple(out);
        JanetFiber *body = janet_unwrap_fiber(pair[0]);

        out = pair[1];

        if (janet_fiber_status(body) == JANET_STATUS_ERROR) {
            *failed = body;
            signal = JANET_SIGNAL_ERROR;
        }
    } else if (signal == JANET_SIGNAL_ERROR && janet_fiber_status(driver) == JANET_STATUS_ERROR) {
        *failed = driver;
    }

    if (*failed != NULL) {
        form_failed = janet_wrap_fiber(*failed);
        janet_gcroot(form_failed);
    }

    janet_gcunroot(janet_wrap_fiber(driver));
    *value = out;

    return signal;
}

/* Parses, compiles, and runs each top-level form in order, as `janet_dobytes` does. */
static uniterm_script_status evaluate(JanetTable *env, const char *name, const uint8_t *source,
                                      size_t length, uniterm_script_failure *failure) {
    JanetString where = janet_cstring(name);
    JanetParser *parser = janet_abstract(&janet_parser_type, sizeof(JanetParser));
    size_t index = 0;

    janet_gcroot(janet_wrap_string(where));
    janet_parser_init(parser);
    janet_gcroot(janet_wrap_abstract(parser));

    uniterm_script_status result = UNITERM_SCRIPT_OK;

    while (result == UNITERM_SCRIPT_OK) {
        while (result == UNITERM_SCRIPT_OK && janet_parser_has_more(parser)) {
            Janet form = janet_parser_produce(parser);
            JanetCompileResult compiled = janet_compile(form, env, where);

            if (compiled.status != JANET_COMPILE_OK) {
                int32_t line = (int32_t)parser->line;
                int32_t column = (int32_t)parser->column;

                if (compiled.error_mapping.line > 0 && compiled.error_mapping.column > 0) {
                    line = compiled.error_mapping.line;
                    column = compiled.error_mapping.column;
                }

                fill_failure(failure, line, column, (const char *)compiled.error);
                result = UNITERM_SCRIPT_COMPILE_ERROR;

                break;
            }

            JanetFunction *thunk = janet_thunk(compiled.funcdef);
            JanetFiber *fiber = NULL;
            Janet value = janet_wrap_nil();

            JanetSignal signal = run_form(env, thunk, &fiber, &value);

            if (signal == JANET_SIGNAL_INTERRUPT) {
                result = UNITERM_SCRIPT_INTERRUPTED;
            } else if (signal != JANET_SIGNAL_OK) {
                int32_t line = 0;
                int32_t column = 0;

                if (fiber != NULL) runtime_position(fiber, &line, &column);
                describe_value(value, line, column, failure);
                result = UNITERM_SCRIPT_RUNTIME_ERROR;
            }
        }

        if (result != UNITERM_SCRIPT_OK) break;

        enum JanetParserStatus status = janet_parser_status(parser);

        if (status == JANET_PARSE_DEAD) break;

        if (status == JANET_PARSE_ERROR) {
            fill_failure(failure, (int32_t)parser->line, (int32_t)parser->column,
                         janet_parser_error(parser));
            result = UNITERM_SCRIPT_PARSE_ERROR;

            break;
        }

        if (index >= length) {
            janet_parser_eof(parser);
        } else {
            janet_parser_consume(parser, source[index++]);
        }
    }

    janet_gcunroot(janet_wrap_abstract(parser));
    janet_gcunroot(janet_wrap_string(where));

    return result;
}

static uniterm_script_status run_entry(const uniterm_host *host, const char *name,
                                       const uint8_t *source, size_t length,
                                       const uniterm_package *package, uint32_t sandbox_flags,
                                       const char *const *arguments, size_t argument_count,
                                       uniterm_script_failure *failure);

/* A plain script keeps Janet's own module paths and loaders. */
uniterm_script_status uniterm_janet_run(const uniterm_host *host, const char *name,
                                        const uint8_t *source, size_t length,
                                        uint32_t sandbox_flags, const char *const *arguments,
                                        size_t argument_count, uniterm_script_failure *failure) {
    active_input_run = INPUT_RUN_UNDECLARED;
    active_input = NULL;

    return run_entry(host, name, source, length, NULL, sandbox_flags, arguments, argument_count,
                     failure);
}

/*
 * `declare-permissions` expands to nothing. The declaration grants nothing at run time, because
 * the app read it before the file ran. The binding exists so that a misspelled form fails as an
 * unbound symbol instead of running as an ordinary call.
 */
static void bind_declaration_form(JanetTable *env) {
    Janet ignored;

    if (janet_dostring(env, "(defmacro declare-permissions [& _] nil)", "uniterm-declare",
                       &ignored) != 0) {
        janet_panic("the declaration form did not install");
    }
}

/*
 * The package loader.
 *
 * One package runs per VM, on the VM's thread, so its files are kept in statics for the run. The
 * resolver and the opener are host functions with names no script would choose, reached through
 * the one module path and the one loader this file installs. A script that calls them directly
 * gets only its own package's files, which an import already gives it.
 */
static const uniterm_package *active_package;
static JanetTable *package_env;

static int package_index(const char *name) {
    if (active_package == NULL) return -1;

    for (size_t index = 0; index < active_package->count; index++) {
        if (strcmp(active_package->names[index], name) == 0) return (int)index;
    }

    return -1;
}

/*
 * Joins `base`, the importing file's folder, with a relative import path, folding `.` and `..`.
 * Returns 0 and leaves `out` empty when the path climbs out of the package or does not fit.
 */
static int package_join(const char *base, const char *relative, char *out, size_t capacity) {
    char joined[1024];
    int written = snprintf(joined, sizeof(joined), "%s%s%s", base, base[0] ? "/" : "", relative);

    out[0] = '\0';

    if (written < 0 || (size_t)written >= sizeof(joined)) return 0;

    const char *parts[64];
    size_t lengths[64];
    size_t depth = 0;
    const char *cursor = joined;

    while (*cursor) {
        const char *end = strchr(cursor, '/');
        size_t length = end ? (size_t)(end - cursor) : strlen(cursor);

        if (length == 0 || (length == 1 && cursor[0] == '.')) {
        } else if (length == 2 && cursor[0] == '.' && cursor[1] == '.') {
            if (depth == 0) return 0;

            depth--;
        } else {
            if (depth == 64) return 0;

            parts[depth] = cursor;
            lengths[depth] = length;
            depth++;
        }

        if (!end) break;

        cursor = end + 1;
    }

    size_t used = 0;

    for (size_t index = 0; index < depth; index++) {
        if (used + lengths[index] + 2 > capacity) return 0;

        if (index > 0) out[used++] = '/';

        memcpy(out + used, parts[index], lengths[index]);
        used += lengths[index];
    }

    out[used] = '\0';

    return used > 0;
}

/*
 * The one module path. `uniterm`, `uniterm/browser`, and `uniterm/canvas` are the bundled modules,
 * and a packaged file of any of those names is never read.
 *
 * Only a path that starts with ./ or ../ names a file of the package, as `<path>.janet` or
 * `<path>/init.janet`. Anything else finds nothing, such as a bare name Janet would look for on its
 * system path or an absolute path.
 */
static Janet cfun_package_resolve(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    const char *path = (const char *)janet_getstring(argv, 0);

    if (strcmp(path, "uniterm") == 0) return janet_cstringv("uniterm");

    if (strcmp(path, "uniterm/browser") == 0) return janet_cstringv("uniterm/browser");

    if (strcmp(path, "uniterm/canvas") == 0) return janet_cstringv("uniterm/canvas");

    if (strncmp(path, "./", 2) != 0 && strncmp(path, "../", 3) != 0) return janet_wrap_nil();

    char base[1024] = "";
    Janet current = janet_dyn("current-file");

    if (janet_checktype(current, JANET_STRING)) {
        const char *file = (const char *)janet_unwrap_string(current);
        const char *slash = strrchr(file, '/');

        if (slash != NULL && (size_t)(slash - file) < sizeof(base)) {
            memcpy(base, file, (size_t)(slash - file));
            base[slash - file] = '\0';
        }
    }

    char joined[1024];

    if (!package_join(base, path, joined, sizeof(joined) - 16)) return janet_wrap_nil();

    static const char *const suffixes[] = {".janet", "/init.janet"};
    char candidate[1040];

    for (size_t index = 0; index < 2; index++) {
        snprintf(candidate, sizeof(candidate), "%s%s", joined, suffixes[index]);

        if (package_index(candidate) >= 0) return janet_cstringv(candidate);
    }

    return janet_wrap_nil();
}

/*
 * Hands the one module loader a package file: its source, and a fresh environment whose current
 * file is the file's packaged path, as Janet's own source loader sets up.
 */
static Janet cfun_package_open(int32_t argc, Janet *argv) {
    janet_fixarity(argc, 1);

    const char *name = (const char *)janet_getstring(argv, 0);
    int index = package_index(name);

    if (index < 0 || package_env == NULL) janet_panicf("%s is not a file of the package", name);

    JanetTable *env = janet_table(0);

    env->proto = package_env;
    janet_table_put(env, janet_ckeywordv("current-file"), janet_cstringv(name));
    janet_table_put(env, janet_ckeywordv("source"), janet_cstringv(name));

    Janet opened[2] = {janet_wrap_table(env),
                       janet_stringv(active_package->sources[index],
                                     (int32_t)active_package->lengths[index])};

    return janet_wrap_tuple(janet_tuple_n(opened, 2));
}

static const JanetReg package_cfuns[] = {
    {"_uniterm/package-resolve", cfun_package_resolve, NULL},
    {"_uniterm/package-open", cfun_package_open, NULL},
    {NULL, NULL, NULL}};

/*
 * Replaces Janet's module paths and loaders with the package's, in the arrays every import reads.
 * Janet's source, native, and image loaders are removed, not only bypassed.
 *
 * The loader runs a module's forms with Janet's own `run-context`, inside the importing form's
 * fiber. A module that waits on the event loop while it loads suspends that fiber, and the host
 * runs the loop as it does for a wait in the entry. So the import returns once the module has
 * loaded. A loader that ran each form on a fiber of its own from C could not wait.
 *
 * `run-context` prints Janet's lint warnings, and the entry's own compile prints none. The loader
 * turns them off for a module, so a package's files are all compiled alike.
 *
 * A module that fails raises in the importing code. A parse error, a compile error, and an error
 * whose value is text raise a message that names the module's file and the failing line. Any other
 * error value is raised as it is, so code that catches the import can read it.
 */
static void install_package_loader(JanetTable *env) {
    janet_cfuns(env, NULL, package_cfuns);

    static const char setup[] =
        "(array/clear module/paths)\n"
        "(array/push module/paths [(fn [path] (_uniterm/package-resolve path)) :uniterm-package])\n"
        "(each loader (keys module/loaders) (put module/loaders loader nil))\n"
        "(put module/loaders :uniterm-package\n"
        "  (fn [path & _]\n"
        "    (def [env source] (_uniterm/package-open path))\n"
        "    (put env *lint-warn* :none)\n"
        "    (var sent false)\n"
        "    (var failure nil)\n"
        "    (var raised nil)\n"
        "    (defn fail [message]\n"
        "      (put env :exit true)\n"
        "      (unless (or failure raised) (set failure message)))\n"
        "    (defn located [fiber text]\n"
        "      (def stack (debug/stack fiber))\n"
        "      (def frame (or (find |(and (= (get $ :source) path) (get $ :source-line)) stack)\n"
        "                     (find |(get $ :source-line) stack)))\n"
        "      (if frame\n"
        "        (string (get frame :source path) \":\" (frame :source-line) \":\"\n"
        "                (frame :source-column) \": \" text)\n"
        "        (string path \": \" text)))\n"
        "    (run-context\n"
        "      {:env env\n"
        "       :source path\n"
        "       :chunks (fn [buffer _]\n"
        "                 (unless sent\n"
        "                   (set sent true)\n"
        "                   (buffer/push buffer source)))\n"
        "       :on-parse-error (fn [parser where]\n"
        "                         (def [line column] (parser/where parser))\n"
        "                         (fail (string where \":\" line \":\" column \": parse error: \"\n"
        "                                       (parser/error parser))))\n"
        "       :on-compile-error (fn [message _ where line column]\n"
        "                           (fail (string where \":\" (or line 0) \":\" (or column 0)\n"
        "                                         \": compile error: \" message)))\n"
        "       :on-status (fn [fiber value]\n"
        "                    (unless (= (fiber/status fiber) :dead)\n"
        "                      (put env :exit true)\n"
        "                      (unless (or failure raised) (set raised [fiber value]))))})\n"
        "    (when failure (error failure))\n"
        "    (when raised\n"
        "      (def [fiber value] raised)\n"
        "      (if (bytes? value)\n"
        "        (error (located fiber value))\n"
        "        (propagate value fiber)))\n"
        "    env))\n";
    Janet ignored;

    if (janet_dostring(env, setup, "uniterm-package-loader", &ignored) != 0) {
        janet_panic("the package loader did not install");
    }
}

uniterm_script_status uniterm_janet_run_package(const uniterm_host *host, const char *entry,
                                                const uniterm_package *package,
                                                uint32_t sandbox_flags,
                                                const char *const *arguments,
                                                size_t argument_count,
                                                uniterm_script_failure *failure) {
    memset(failure, 0, sizeof(*failure));

    active_package = package;
    active_input_run = INPUT_RUN_PACKAGE;
    active_input = NULL;

    int index = package_index(entry);

    if (index < 0) {
        active_package = NULL;
        active_input_run = INPUT_RUN_UNDECLARED;
        fill_failure(failure, 0, 0, "the entry is not a file of the package");

        return UNITERM_SCRIPT_START_FAILED;
    }

    uniterm_script_status status =
        run_entry(host, entry, package->sources[index], package->lengths[index], package,
                  sandbox_flags, arguments, argument_count, failure);

    active_package = NULL;
    package_env = NULL;
    active_input_run = INPUT_RUN_UNDECLARED;

    return status;
}

/*
 * A declared file runs with the package loader and no package files, so an import finds only the
 * bundled uniterm module.
 */
uniterm_script_status uniterm_janet_run_declared(const uniterm_host *host, const char *name,
                                                 const uint8_t *source, size_t length,
                                                 uint32_t sandbox_flags,
                                                 const char *const *arguments,
                                                 size_t argument_count,
                                                 const uniterm_input *input,
                                                 uniterm_script_failure *failure) {
    static const uniterm_package none = {NULL, NULL, NULL, 0};

    active_package = &none;
    active_input = input;
    active_input_run = input != NULL ? INPUT_RUN_FILE_WITH_INPUT : INPUT_RUN_FILE_WITHOUT_INPUT;

    uniterm_script_status status = run_entry(host, name, source, length, &none, sandbox_flags,
                                             arguments, argument_count, failure);

    active_package = NULL;
    package_env = NULL;
    active_input = NULL;
    active_input_run = INPUT_RUN_UNDECLARED;

    return status;
}

/*
 * Every entry into Janet happens under one boundary. A panic in the core environment, the module
 * registration, or the evaluation lands here and comes back as a failure, so a longjmp never
 * leaves this function.
 */
static uniterm_script_status run_entry(const uniterm_host *host, const char *name,
                                       const uint8_t *source, size_t length,
                                       const uniterm_package *package, uint32_t sandbox_flags,
                                       const char *const *arguments, size_t argument_count,
                                       uniterm_script_failure *failure) {
    memset(failure, 0, sizeof(*failure));

    if (janet_init() != 0) {
        fill_failure(failure, 0, 0, "Janet did not start");

        return UNITERM_SCRIPT_START_FAILED;
    }

    volatile uniterm_script_status result = UNITERM_SCRIPT_OK;
    volatile int evaluating = 0;
    volatile int installed = 0;
    JanetTryState state;

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        JanetTable *env = janet_core_env(NULL);

        install_form_driver(env);
        active_host = host;
        register_module(env);

        JanetArray *args = janet_array((int32_t)argument_count);

        for (size_t index = 0; index < argument_count; index++) {
            janet_array_push(args, janet_cstringv(arguments[index]));
        }

        janet_table_put(env, janet_ckeywordv("args"), janet_wrap_array(args));
        bind_declaration_form(env);

        if (package != NULL) {
            package_env = env;
            janet_table_put(env, janet_ckeywordv("current-file"), janet_cstringv(name));
            install_package_loader(env);
        }

        janet_sandbox(sandbox_flags);

        if (run_sigint_requested) {
            struct sigaction action;

            memset(&action, 0, sizeof(action));
            action.sa_handler = interrupt_on_sigint;
            action.sa_flags = SA_RESTART;
            sigemptyset(&action.sa_mask);
            installed = sigaction(SIGINT, &action, NULL) == 0;

            interrupt_attach(1);

            if (installed) {
                sigset_t set;

                sigemptyset(&set);
                sigaddset(&set, SIGINT);
                pthread_sigmask(SIG_UNBLOCK, &set, NULL);
            }
        }

        evaluating = 1;
        guard_reset();

        if (installed) __atomic_store_n(&interrupt_evaluating, 1, __ATOMIC_SEQ_CST);

        result = evaluate(env, name, source, length, failure);

        janet_restore(&state);
    } else {
        Janet payload = state.payload;

        janet_restore(&state);
        describe_value(payload, 0, 0, failure);

        result = evaluating ? UNITERM_SCRIPT_RUNTIME_ERROR : UNITERM_SCRIPT_START_FAILED;
    }

    if (installed) interrupt_detach();

    run_sigint_requested = 0;
    active_host = NULL;
    janet_deinit();

    return result;
}

/*
 * The REPL.
 *
 * The loop is this file's own and not Janet's `repl` function, so an interrupt returns to the
 * prompt through code that can be read here. Each form runs in a fiber of its own, as `evaluate`
 * runs a script's, and a signal other than OK ends that form and nothing else.
 */

/*
 * Puts the terminal's signal characters back before a form runs. The line editor restores the
 * settings it found at its read. A terminal that started without ISIG would keep Ctrl-C a plain
 * byte for the whole session. A restore the editor could not finish would do the same.
 */
static void repl_ensure_terminal_signals(void) {
    struct termios settings;

    if (!isatty(STDIN_FILENO) || tcgetattr(STDIN_FILENO, &settings) != 0) return;

    if (settings.c_lflag & ISIG) return;

    settings.c_lflag |= ISIG;
    tcsetattr(STDIN_FILENO, TCSANOW, &settings);
}

void uniterm_janet_block_sigint(void) {
    sigset_t set;

    sigemptyset(&set);
    sigaddset(&set, SIGINT);
    pthread_sigmask(SIG_BLOCK, &set, NULL);
}

void uniterm_janet_repl_seed(const uint8_t *text, size_t length) {
    char *copy = malloc(length + 1);

    if (copy == NULL) return;

    memcpy(copy, text, length);
    copy[length] = '\0';

    uniterm_line_seed(copy);
    free(copy);
}

static void repl_report_running(const uniterm_repl_host *repl, int32_t running) {
    if (repl->running != NULL) repl->running(repl->userdata, running);
}

/*
 * Compiles and runs one form, then prints what Janet's own REPL prints for it. Returns 1 when the
 * form was interrupted, so the caller abandons the rest of the line.
 */
static int repl_run_form(JanetTable *env, Janet form, JanetString where, size_t line,
                          size_t column, const uniterm_repl_host *repl) {
    JanetCompileResult compiled = janet_compile(form, env, where);

    if (compiled.status != JANET_COMPILE_OK) {
        int32_t error_line = (int32_t)line;
        int32_t error_column = (int32_t)column;

        if (compiled.error_mapping.line > 0 && compiled.error_mapping.column > 0) {
            error_line = compiled.error_mapping.line;
            error_column = compiled.error_mapping.column;
        }

        janet_eprintf("%s:%d:%d: compile error: %S\n", (const char *)where, error_line,
                      error_column, compiled.error);

        return 0;
    }

    JanetFunction *thunk = janet_thunk(compiled.funcdef);
    JanetFiber *fiber = NULL;
    Janet value = janet_wrap_nil();

    repl_report_running(repl, 1);
    guard_reset();
    __atomic_store_n(&interrupt_evaluating, 1, __ATOMIC_SEQ_CST);

    JanetSignal signal = run_form(env, thunk, &fiber, &value);

    interrupt_settle();
    repl_report_running(repl, 0);

    int interrupted = signal == JANET_SIGNAL_INTERRUPT;

    if (interrupted) {
        janet_eprintf("interrupted\n");
    } else if (signal == JANET_SIGNAL_OK || signal == JANET_SIGNAL_YIELD) {
        JanetTable *holder = janet_table(1);

        janet_table_put(holder, janet_ckeywordv("value"), value);
        janet_table_put(env, janet_csymbolv("_"), janet_wrap_table(holder));
        janet_printf("%q\n", value);
    } else if (fiber != NULL) {
        janet_stacktrace(fiber, value);
    } else {
        janet_eprintf("error: %v\n", value);
    }

    return interrupted;
}

/* The prompt Janet's REPL shows: the line, and the delimiters still open. */
static void repl_prompt(JanetParser *parser, char *prompt, size_t capacity) {
    char delimiters[64];

    delimiters[0] = '\0';

    JanetCFunction state_of = janet_unwrap_cfunction(janet_resolve_core("parser/state"));
    Janet arguments[2] = {janet_wrap_abstract(parser), janet_ckeywordv("delimiters")};
    Janet state = state_of(2, arguments);

    if (janet_checktype(state, JANET_STRING)) {
        JanetString text = janet_unwrap_string(state);
        int32_t length = janet_string_length(text);

        if ((size_t)length >= sizeof(delimiters)) length = (int32_t)sizeof(delimiters) - 1;

        memcpy(delimiters, text, (size_t)length);
        delimiters[length] = '\0';
    }

    snprintf(prompt, capacity, "repl:%d:%s> ", (int)parser->line, delimiters);
}

/* Feeds one entered line to the parser, and runs each form it completes. */
static void repl_handle_line(JanetTable *env, JanetParser *parser, JanetBuffer *line,
                             JanetString where, const uniterm_repl_host *repl) {
    int32_t length = line->count;

    if (length > 0 && line->data[length - 1] == '\n') length--;

    if (length > 0 && repl->line != NULL) repl->line(repl->userdata, line->data, (size_t)length);

    for (int32_t index = 0; index < line->count; index++) {
        janet_parser_consume(parser, line->data[index]);

        if (janet_parser_status(parser) == JANET_PARSE_ERROR) {
            janet_eprintf("%s:%d:%d: parse error: %s\n", (const char *)where, (int)parser->line,
                          (int)parser->column, janet_parser_error(parser));
            janet_parser_flush(parser);

            return;
        }

        while (janet_parser_has_more(parser)) {
            size_t form_line = parser->line;
            size_t form_column = parser->column;

            if (repl_run_form(env, janet_parser_produce(parser), where, form_line, form_column,
                              repl)) {
                janet_parser_flush(parser);

                return;
            }
        }
    }
}

static void repl_loop(JanetTable *env, const uniterm_repl_host *repl) {
    JanetBuffer *line = janet_buffer(256);
    JanetParser *parser = janet_abstract(&janet_parser_type, sizeof(JanetParser));
    JanetString where = janet_cstring("repl");

    janet_parser_init(parser);
    janet_gcroot(janet_wrap_buffer(line));
    janet_gcroot(janet_wrap_abstract(parser));
    janet_gcroot(janet_wrap_string(where));

    for (;;) {
        char prompt[96];
        uniterm_line_result result;
        JanetTryState state;

        interrupt_settle();
        fflush(stdout);
        fflush(stderr);

        repl_prompt(parser, prompt, sizeof(prompt));
        result = uniterm_line_read(prompt, line, env);

        if (result == UNITERM_LINE_EOF) break;

        if (result == UNITERM_LINE_CANCEL) {
            janet_parser_flush(parser);

            continue;
        }

        repl_ensure_terminal_signals();

        if (janet_try(&state) == JANET_SIGNAL_OK) {
            repl_handle_line(env, parser, line, where, repl);
            janet_restore(&state);
        } else {
            Janet payload = state.payload;
            uniterm_script_failure described;

            janet_restore(&state);
            interrupt_settle();
            describe_value(payload, 0, 0, &described);
            janet_eprintf("error: %s\n", described.message);
        }
    }

    janet_gcunroot(janet_wrap_string(where));
    janet_gcunroot(janet_wrap_abstract(parser));
    janet_gcunroot(janet_wrap_buffer(line));
}

uniterm_script_status uniterm_janet_repl(const uniterm_host *host, const uniterm_repl_host *repl,
                                         uint32_t sandbox_flags, uniterm_script_failure *failure) {
    memset(failure, 0, sizeof(*failure));

    active_input_run = INPUT_RUN_UNDECLARED;
    active_input = NULL;

    if (janet_init() != 0) {
        fill_failure(failure, 0, 0, "Janet did not start");

        return UNITERM_SCRIPT_START_FAILED;
    }

    volatile uniterm_script_status result = UNITERM_SCRIPT_OK;
    volatile int installed = 0;
    JanetTryState state;

    if (janet_try(&state) == JANET_SIGNAL_OK) {
        JanetTable *core = janet_core_env(NULL);

        install_form_driver(core);
        active_host = host;
        register_module(core);

        JanetTable *env = janet_table(0);

        env->proto = core;
        janet_gcroot(janet_wrap_table(env));

        Janet ignored;

        if (janet_dostring(env, "(import uniterm)", "repl", &ignored) != 0) {
            janet_panic("the uniterm module did not load");
        }

        janet_sandbox(sandbox_flags);

        interrupt_attach(0);

        struct sigaction action;
        sigset_t set;

        memset(&action, 0, sizeof(action));
        action.sa_handler = interrupt_on_sigint;
        action.sa_flags = SA_RESTART;
        sigemptyset(&action.sa_mask);
        installed = sigaction(SIGINT, &action, NULL) == 0;

        sigemptyset(&set);
        sigaddset(&set, SIGINT);
        pthread_sigmask(SIG_UNBLOCK, &set, NULL);

        repl_loop(env, repl);
        janet_restore(&state);
    } else {
        Janet payload = state.payload;

        janet_restore(&state);
        describe_value(payload, 0, 0, failure);

        result = UNITERM_SCRIPT_RUNTIME_ERROR;
    }

    interrupt_detach();
    active_host = NULL;
    uniterm_line_close();
    janet_deinit();

    return result;
}

void uniterm_janet_drop_environment(void) {
    char **empty = calloc(1, sizeof(char *));

    if (empty != NULL) *_NSGetEnviron() = empty;
}

size_t uniterm_janet_environment_count(void) {
    char **entry = *_NSGetEnviron();
    size_t count = 0;

    while (entry != NULL && *entry != NULL) {
        count++;
        entry++;
    }

    return count;
}
