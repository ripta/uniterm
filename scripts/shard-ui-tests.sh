#!/usr/bin/env bash
set -euo pipefail

# Splits UI test classes into shards by expected time. Each shard takes a contiguous range of the
# name-sorted classes, balanced by each class's weight. A class whose weight midpoint lands exactly
# on a cut goes to the lower-numbered shard.
#
# A class's weight is its recorded seconds from the times file, rounded up. A class the file does not
# name weighs its test count times the recorded seconds per test of the classes it does name, so a
# new class still counts for its tests. With no times file, or one that names no listed class, every
# class weighs its test count. Test counts alone let one slow class crowd a shard past CI's step
# limit, as BrowserFullscreenUITests did.
#
# With a selection, only the classes it names are split. A name the listing lacks fails, since the
# selection was read from the source and the listing from the built bundle.
#
# Usage: shard-ui-tests.sh <shard> <total-shards> <class-list-file> <count-file> [<times-file> [<selection>]]
#   <shard>: 0-based shard index
#   <total-shards>: total number of shards
#   <class-list-file>: file with one line per class, format: "ClassName TestCount"
#   <count-file>: file to write the shard's test count to
#   <times-file>: optional file with one line per class, format: "ClassName Seconds". Lines that
#     start with # are comments
#   <selection>: optional space-separated class names. Empty means every listed class
#
# Writes the shard's classes to stdout, one per line.
# Writes the shard's test count to <count-file>.
# Exits nonzero when the split is invalid or the shard is out of range.

if [[ $# -lt 4 || $# -gt 6 ]]; then
  echo "Usage: $0 <shard> <total-shards> <class-list-file> <count-file> [<times-file> [<selection>]]" >&2
  exit 1
fi

shard="$1"
total_shards="$2"
list_file="$3"
count_file="$4"
times_file="${5:-}"
selection="${6:-}"

# Validate arguments.
if [[ -z "$shard" ]] || [[ -z "$total_shards" ]]; then
  echo "Error: shard and total-shards must not be empty" >&2
  exit 1
fi

if ! [[ "$shard" =~ ^[0-9]+$ ]] || ! [[ "$total_shards" =~ ^[0-9]+$ ]]; then
  echo "Error: shard and total-shards must be numbers" >&2
  exit 1
fi

if [[ "$shard" -lt 0 ]] || [[ "$shard" -ge "$total_shards" ]]; then
  echo "Error: shard $shard out of range 0..$((total_shards - 1))" >&2
  exit 1
fi

if [[ ! -f "$list_file" ]]; then
  echo "Error: class list file not found: $list_file" >&2
  exit 1
fi

if [[ -n "$times_file" && ! -f "$times_file" ]]; then
  echo "Error: times file not found: $times_file" >&2
  exit 1
fi

listing="$list_file"
if [[ -n "$selection" ]]; then
  for name in $selection; do
    if ! awk -v name="$name" '$1 == name { found = 1 } END { exit !found }' "$list_file"; then
      echo "Error: the selection names a test class the bundle lacks: $name" >&2
      exit 1
    fi
  done
  listing="$(mktemp)"
  trap 'rm -f "$listing"' EXIT
  awk -v selection="$selection" 'BEGIN { split(selection, names, " "); for (i in names) wanted[names[i]] = 1 }
    $1 in wanted' "$list_file" >"$listing"
fi

# Run the split in awk. Sort by class name under LC_ALL=C, pipe directly into awk. The split
# computes the whole partition and fails unless every class lands in exactly one shard and the
# listing holds at least one test.
LC_ALL=C sort -k1,1 "$listing" | LC_ALL=C awk -v shard="$shard" -v total_shards="$total_shards" -v count_file="$count_file" \
  -v times_file="$times_file" '
BEGIN {
  if (total_shards < 1) {
    print "Error: total_shards must be at least 1" >"/dev/stderr"
    exit 1
  }

  if (times_file != "") {
    line_number = 0
    while ((getline line < times_file) > 0) {
      line_number++
      if (line ~ /^[[:space:]]*(#|$)/) continue
      field_count = split(line, field, /[[:space:]]+/)
      if (field_count != 2 || field[2] !~ /^[0-9]+(\.[0-9]+)?$/) {
        print "Error: invalid times line " line_number ", expected \"ClassName Seconds\": " line >"/dev/stderr"
        failed = 1
        exit 1
      }
      recorded[field[1]] = field[2]
    }
    close(times_file)
  }
}

{
  if (NF != 2) {
    print "Error: invalid line format, expected \"ClassName TestCount\": " $0 >"/dev/stderr"
    exit 1
  }
  class_name[NR] = $1
  test_count[NR] = $2
  if ($2 !~ /^[0-9]+$/ || $2 < 1) {
    print "Error: test count must be a positive integer: " $0 >"/dev/stderr"
    exit 1
  }
  total_tests += $2
  num_classes = NR
}

END {
  if (failed) exit 1

  if (num_classes == 0) {
    print "Error: no classes in listing" >"/dev/stderr"
    exit 1
  }
  if (total_tests == 0) {
    print "Error: listing holds no tests" >"/dev/stderr"
    exit 1
  }

  # Each class weighs whole seconds, so the split below stays in integer arithmetic.
  recorded_seconds = 0
  recorded_tests = 0
  for (i = 1; i <= num_classes; i++) {
    if (class_name[i] in recorded) {
      recorded_seconds += recorded[class_name[i]]
      recorded_tests += test_count[i]
    }
  }

  total_weight = 0
  for (i = 1; i <= num_classes; i++) {
    if (class_name[i] in recorded) {
      weight[i] = int(recorded[class_name[i]])
      if (weight[i] < recorded[class_name[i]]) weight[i]++
    } else if (recorded_tests > 0) {
      weight[i] = int(test_count[i] * recorded_seconds / recorded_tests + 0.5)
    } else {
      weight[i] = test_count[i]
    }
    if (weight[i] < 1) weight[i] = 1
    total_weight += weight[i]
  }

  # Compute the partition using integer arithmetic. Each class goes to the shard whose range holds
  # the midpoint of its weight in the running total. A midpoint that lands exactly on a cut goes to
  # the lower-numbered shard.
  #
  # Let m2 = 2 * running + weight. That is twice the midpoint.
  # The shard is ceil(m2 * SHARDS / (2 * total)), clamped to at least 1, then converted to 0-based.
  # In integer arithmetic: floor((m2 * SHARDS + 2 * total - 1) / (2 * total)), then subtract 1.
  running_weight = 0
  previous = -1

  for (i = 1; i <= num_classes; i++) {
    m2 = 2 * running_weight + weight[i]
    target_shard_1based = int((m2 * total_shards + 2 * total_weight - 1) / (2 * total_weight))
    if (target_shard_1based < 1) target_shard_1based = 1
    target_shard = target_shard_1based - 1
    if (target_shard >= total_shards) target_shard = total_shards - 1

    # One slow class can span a whole shard of a small selection, which would leave that shard
    # empty. So no shard is passed over, and enough classes are kept for the shards after this one.
    if (num_classes >= total_shards) {
      if (target_shard > previous + 1) target_shard = previous + 1
      lowest = total_shards - (num_classes - i) - 1
      if (target_shard < lowest) target_shard = lowest
    }
    previous = target_shard

    class_shard[i] = target_shard
    running_weight += weight[i]
    shard_test_counts[target_shard] += test_count[i]
  }

  # Verify every class landed in exactly one shard.
  for (i = 1; i <= num_classes; i++) {
    if (class_shard[i] < 0 || class_shard[i] >= total_shards) {
      print "Error: class " class_name[i] " assigned to invalid shard " class_shard[i] >"/dev/stderr"
      exit 1
    }
  }

  # Verify partition coverage. Count how many classes each shard has.
  for (i = 1; i <= num_classes; i++) {
    shard_class_counts[class_shard[i]]++
  }
  coverage = 0
  for (s = 0; s < total_shards; s++) {
    coverage += shard_class_counts[s]
  }
  if (coverage != num_classes) {
    print "Error: partition covers " coverage " classes, expected " num_classes >"/dev/stderr"
    exit 1
  }

  # Print the requested shard'\''s classes in order.
  for (i = 1; i <= num_classes; i++) {
    if (class_shard[i] == shard) {
      print class_name[i]
    }
  }

  # Write the shard'\''s test count to the count file.
  print shard_test_counts[shard] >count_file
}
'
