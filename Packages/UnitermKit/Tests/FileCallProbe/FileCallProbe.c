// A test-only probe that records the file-system calls an image makes on a watched path.
//
// libghostty is linked into the test bundle as a static archive, in the same image as this file.
// Its calls reach libc through the bundle's symbol stubs, so rewriting those stubs sees every call libghostty makes and nothing
// that another image makes. The rewrite follows the public Mach-O layout: the lazy and non-lazy
// symbol pointer sections, their indirect symbol table slots, and the symbol names.

#include "FileCallProbe.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>
#include <dirent.h>
#include <stdlib.h>
#include <mach/mach.h>

#define MAX_EVENTS 256

static fcp_event events[MAX_EVENTS];

// A hook claims a slot with the counter, fills it, and then publishes it with a release store. A
// reader loads the flag with acquire and skips a slot that is not published yet.
static atomic_bool ready[MAX_EVENTS];
static atomic_size_t event_count;
static atomic_bool recording;
static char watched_marker[512];

static void record(const char* call, const char* path) {
  if (!atomic_load(&recording) || path == NULL) return;
  if (strstr(path, watched_marker) == NULL) return;

  size_t slot = atomic_fetch_add(&event_count, 1);
  if (slot >= MAX_EVENTS) return;

  strlcpy(events[slot].call, call, sizeof events[slot].call);
  strlcpy(events[slot].path, path, sizeof events[slot].path);
  events[slot].on_main_thread = pthread_main_np() != 0;
  atomic_store_explicit(&ready[slot], true, memory_order_release);
}

// The path an open descriptor names, or null.
static const char* path_of_fd(int fd, char* buffer) {
  return fcntl(fd, F_GETPATH, buffer) == 0 ? buffer : NULL;
}

static int (*real_open)(const char*, int, ...);
static int (*real_openat)(int, const char*, int, ...);
static int (*real_stat)(const char*, struct stat*);
static int (*real_lstat)(const char*, struct stat*);
static int (*real_fstatat)(int, const char*, struct stat*, int);
static int (*real_access)(const char*, int);
static int (*real_faccessat)(int, const char*, int, int);
static DIR* (*real_opendir)(const char*);
static char* (*real_realpath)(const char*, char*);
static int (*real_getattrlist)(const char*, void*, void*, size_t, unsigned int);
static int (*real_statfs)(const char*, void*);
static int (*real_chdir)(const char*);
static int (*real_fchdir)(int);
static int (*real_fstat)(int, struct stat*);
static ssize_t (*real_readlink)(const char*, char*, size_t);
static ssize_t (*real_readlinkat)(int, const char*, char*, size_t);
static long (*real_pathconf)(const char*, int);
static int (*real_mkdir)(const char*, mode_t);
static int (*real_rmdir)(const char*);
static int (*real_unlink)(const char*);

static int hook_open(const char* path, int flags, ...) {
  mode_t mode = 0;
  if (flags & O_CREAT) {
    va_list args;
    va_start(args, flags);
    mode = (mode_t)va_arg(args, int);
    va_end(args);
  }
  record("open", path);
  return real_open(path, flags, mode);
}

static int hook_openat(int fd, const char* path, int flags, ...) {
  mode_t mode = 0;
  if (flags & O_CREAT) {
    va_list args;
    va_start(args, flags);
    mode = (mode_t)va_arg(args, int);
    va_end(args);
  }
  record("openat", path);
  return real_openat(fd, path, flags, mode);
}

static int hook_stat(const char* path, struct stat* out) {
  record("stat", path);
  return real_stat(path, out);
}

static int hook_lstat(const char* path, struct stat* out) {
  record("lstat", path);
  return real_lstat(path, out);
}

static int hook_fstatat(int fd, const char* path, struct stat* out, int flags) {
  record("fstatat", path);
  return real_fstatat(fd, path, out, flags);
}

static int hook_access(const char* path, int mode) {
  record("access", path);
  return real_access(path, mode);
}

static int hook_faccessat(int fd, const char* path, int mode, int flags) {
  record("faccessat", path);
  return real_faccessat(fd, path, mode, flags);
}

static DIR* hook_opendir(const char* path) {
  record("opendir", path);
  return real_opendir(path);
}

static char* hook_realpath(const char* path, char* resolved) {
  record("realpath", path);
  return real_realpath(path, resolved);
}

static int hook_getattrlist(
    const char* path, void* list, void* buffer, size_t size, unsigned int options) {
  record("getattrlist", path);
  return real_getattrlist(path, list, buffer, size, options);
}

static int hook_statfs(const char* path, void* out) {
  record("statfs", path);
  return real_statfs(path, out);
}

static int hook_chdir(const char* path) {
  record("chdir", path);
  return real_chdir(path);
}

static int hook_fchdir(int fd) {
  char buffer[MAXPATHLEN];
  record("fchdir", path_of_fd(fd, buffer));
  return real_fchdir(fd);
}

static int hook_fstat(int fd, struct stat* out) {
  char buffer[MAXPATHLEN];
  record("fstat", path_of_fd(fd, buffer));
  return real_fstat(fd, out);
}

static ssize_t hook_readlink(const char* path, char* out, size_t size) {
  record("readlink", path);
  return real_readlink(path, out, size);
}

static ssize_t hook_readlinkat(int fd, const char* path, char* out, size_t size) {
  record("readlinkat", path);
  return real_readlinkat(fd, path, out, size);
}

static long hook_pathconf(const char* path, int name) {
  record("pathconf", path);
  return real_pathconf(path, name);
}

static int hook_mkdir(const char* path, mode_t mode) {
  record("mkdir", path);
  return real_mkdir(path, mode);
}

static int hook_rmdir(const char* path) {
  record("rmdir", path);
  return real_rmdir(path);
}

static int hook_unlink(const char* path) {
  record("unlink", path);
  return real_unlink(path);
}

typedef struct {
  const char* name;
  void* replacement;
  void** original;
} binding;

static binding bindings[] = {
    {"_open", (void*)hook_open, (void**)&real_open},
    {"_openat", (void*)hook_openat, (void**)&real_openat},
    {"_stat", (void*)hook_stat, (void**)&real_stat},
    {"_lstat", (void*)hook_lstat, (void**)&real_lstat},
    {"_fstatat", (void*)hook_fstatat, (void**)&real_fstatat},
    {"_access", (void*)hook_access, (void**)&real_access},
    {"_faccessat", (void*)hook_faccessat, (void**)&real_faccessat},
    {"_opendir", (void*)hook_opendir, (void**)&real_opendir},
    {"_realpath$DARWIN_EXTSN", (void*)hook_realpath, (void**)&real_realpath},
    {"_getattrlist", (void*)hook_getattrlist, (void**)&real_getattrlist},
    {"_statfs", (void*)hook_statfs, (void**)&real_statfs},
    {"_chdir", (void*)hook_chdir, (void**)&real_chdir},
    {"_fchdir", (void*)hook_fchdir, (void**)&real_fchdir},
    {"_fstat", (void*)hook_fstat, (void**)&real_fstat},
    {"_readlink", (void*)hook_readlink, (void**)&real_readlink},
    {"_readlinkat", (void*)hook_readlinkat, (void**)&real_readlinkat},
    {"_pathconf", (void*)hook_pathconf, (void**)&real_pathconf},
    {"_mkdir", (void*)hook_mkdir, (void**)&real_mkdir},
    {"_rmdir", (void*)hook_rmdir, (void**)&real_rmdir},
    {"_unlink", (void*)hook_unlink, (void**)&real_unlink},
};

#define BINDING_COUNT (sizeof bindings / sizeof bindings[0])

// Every rewritten slot, so uninstall can put its original pointer back.
typedef struct {
  void** slot;
  void* original;
  bool constant;
} patched_slot;

// Stores one pointer. A slot in __DATA_CONST is read only, so its page is made writable for the
// store and put back to read only after it.
static bool write_slot(void** slot, void* value, bool constant) {
  vm_address_t base = (vm_address_t)slot & ~((vm_address_t)vm_page_size - 1);

  if (constant &&
      vm_protect(mach_task_self(), base, vm_page_size, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) !=
          KERN_SUCCESS) {
    return false;
  }

  *slot = value;

  if (constant) {
    vm_protect(mach_task_self(), base, vm_page_size, 0, VM_PROT_READ);
  }

  return true;
}

static patched_slot patched[256];
static size_t patched_count;

static void patch_section(
    const struct mach_header_64* header, intptr_t slide, const struct section_64* section,
    bool constant,
    const struct nlist_64* symbols, const char* strings, const uint32_t* indirect) {
  uint32_t type = section->flags & SECTION_TYPE;
  if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) return;

  void** slots = (void**)(section->addr + slide);
  size_t count = section->size / sizeof(void*);
  const uint32_t* table = indirect + section->reserved1;

  for (size_t i = 0; i < count; i++) {
    uint32_t index = table[i];
    if (index == INDIRECT_SYMBOL_LOCAL || index == INDIRECT_SYMBOL_ABS) continue;

    const char* name = strings + symbols[index].n_un.n_strx;

    for (size_t b = 0; b < BINDING_COUNT; b++) {
      if (strcmp(name, bindings[b].name) != 0) continue;
      if (patched_count >= sizeof patched / sizeof patched[0]) return;

      void* original = slots[i];
      if (!write_slot(&slots[i], bindings[b].replacement, constant)) continue;

      if (*bindings[b].original == NULL) *bindings[b].original = original;
      patched[patched_count].slot = &slots[i];
      patched[patched_count].original = original;
      patched[patched_count].constant = constant;
      patched_count++;
    }
  }
}

bool fcp_install(const char* marker) {
  Dl_info info;
  if (dladdr((const void*)fcp_install, &info) == 0 || info.dli_fbase == NULL) return false;

  const struct mach_header_64* header = (const struct mach_header_64*)info.dli_fbase;
  intptr_t slide = 0;

  for (uint32_t i = 0; i < _dyld_image_count(); i++) {
    if ((const void*)_dyld_get_image_header(i) == (const void*)header) {
      slide = _dyld_get_image_vmaddr_slide(i);
      break;
    }
  }

  const struct symtab_command* symtab = NULL;
  const struct dysymtab_command* dysymtab = NULL;
  const struct segment_command_64* linkedit = NULL;

  const struct load_command* command = (const struct load_command*)(header + 1);
  for (uint32_t i = 0; i < header->ncmds; i++) {
    if (command->cmd == LC_SYMTAB) symtab = (const struct symtab_command*)command;
    if (command->cmd == LC_DYSYMTAB) dysymtab = (const struct dysymtab_command*)command;
    if (command->cmd == LC_SEGMENT_64) {
      const struct segment_command_64* segment = (const struct segment_command_64*)command;
      if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
    }
    command = (const struct load_command*)((const char*)command + command->cmdsize);
  }

  if (symtab == NULL || dysymtab == NULL || linkedit == NULL) return false;

  uintptr_t linkedit_base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
  const struct nlist_64* symbols = (const struct nlist_64*)(linkedit_base + symtab->symoff);
  const char* strings = (const char*)(linkedit_base + symtab->stroff);
  const uint32_t* indirect = (const uint32_t*)(linkedit_base + dysymtab->indirectsymoff);

  strlcpy(watched_marker, marker, sizeof watched_marker);
  fcp_reset();
  patched_count = 0;

  command = (const struct load_command*)(header + 1);
  for (uint32_t i = 0; i < header->ncmds; i++) {
    if (command->cmd == LC_SEGMENT_64) {
      const struct segment_command_64* segment = (const struct segment_command_64*)command;

      if (strcmp(segment->segname, SEG_DATA) == 0 || strcmp(segment->segname, "__DATA_CONST") == 0) {
        const struct section_64* section = (const struct section_64*)(segment + 1);
        for (uint32_t s = 0; s < segment->nsects; s++) {
          patch_section(
              header, slide, &section[s], strcmp(segment->segname, "__DATA_CONST") == 0, symbols,
              strings, indirect);
        }
      }
    }
    command = (const struct load_command*)((const char*)command + command->cmdsize);
  }

  atomic_store(&recording, true);
  return patched_count > 0;
}

void fcp_uninstall(void) {
  atomic_store(&recording, false);

  for (size_t i = 0; i < patched_count; i++) {
    write_slot(patched[i].slot, patched[i].original, patched[i].constant);
  }

  patched_count = 0;
}

void fcp_reset(void) {
  atomic_store(&event_count, 0);

  for (size_t i = 0; i < MAX_EVENTS; i++) {
    atomic_store_explicit(&ready[i], false, memory_order_release);
  }
}

size_t fcp_event_count(void) {
  size_t count = atomic_load(&event_count);
  return count < MAX_EVENTS ? count : MAX_EVENTS;
}

bool fcp_event_at(size_t index, fcp_event* out) {
  if (index >= MAX_EVENTS || index >= atomic_load(&event_count)) return false;
  if (!atomic_load_explicit(&ready[index], memory_order_acquire)) return false;

  *out = events[index];
  return true;
}

size_t fcp_rebound_count(void) {
  return patched_count;
}

int fcp_selftest_chdir_readlink(const char* path) {
  char current[MAXPATHLEN];
  char link[16];

  if (getcwd(current, sizeof current) == NULL) return -1;

  int result = chdir(path);
  if (result == 0) chdir(current);

  readlink(path, link, sizeof link);
  return result;
}

int fcp_selftest_openat(const char* path) {
  int fd = openat(AT_FDCWD, path, O_RDONLY | O_DIRECTORY);
  if (fd >= 0) close(fd);
  return fd;
}
