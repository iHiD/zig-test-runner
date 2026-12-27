#!/usr/bin/env bash

# Synopsis:
# Build the program in a folder once, so that bin/run-program.sh can run it.

# Arguments:
# $1: path to the folder that holds the program, with main.zig as its entry file

# Output:
# Leaves the program in the folder as "program".
# The compiler's output, error output and exit code.

# Example:
# ./bin/build-program.sh path/to/program/folder/

# shellcheck source=bin/zig-cache.sh
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/zig-cache.sh"

if [[ -z "$1" ]]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\n' > "${INTEROP_CALLS}"
fi

cd "$1" || exit 1

# Anything the cache step prints is about the runner, so it stays out of the
# compiler's error output.
use_writable_cache 2> /dev/null

# The target is the one bin/run.sh uses, so the build finds the standard
# library's parts in the cache the image ships.
zig build-exe -target x86_64-linux-musl -femit-bin=program main.zig
exit_code=$?

# Zig can leave a file behind when the build fails.
if (( exit_code != 0 )) && [[ -e program ]]; then
    rm program
fi
exit "${exit_code}"
