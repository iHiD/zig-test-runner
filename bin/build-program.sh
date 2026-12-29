#!/usr/bin/env bash

# Synopsis:
# Build the program in a folder once, so that bin/run-program.sh can run it.

# Arguments:
# $1: path to the folder that holds the program, with main.zig as its entry file

# Output:
# Leaves the program in the folder as "program".
# The compiler's output, error output and exit code.
# If a copy built with stdout/worlds_root.zig builds as well, "program" is that build,
# which sends each print as a @stdout_written event with its line.

# Example:
# ./bin/build-program.sh path/to/program/folder/

# shellcheck source=bin/zig-cache.sh
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/zig-cache.sh"

if [[ -z "$1" ]]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

cd "$1" || exit 1

# Anything the cache step prints is about the runner, so it stays out of the
# compiler's error output.
use_writable_cache 2> /dev/null

# An earlier hooked build is out of date.
rm -rf .worlds

# Builds the program in .worlds/, with stdout/worlds_root.zig as its root,
# which sends what the program prints to the calls pipe with the printing line.
build_hooked() {
    mkdir .worlds || return
    cp ./*.zig "${runner_dir}"/stdout/*.zig .worlds/ || return
    zig build-exe -target x86_64-linux-musl -femit-bin=.worlds/program .worlds/worlds_root.zig 2> .worlds/errors
}

# Each build takes about a second, so the hooked build goes first, and
# main.zig is built as it is only if that fails. That build's errors are the
# ones the student sees, because they name the student's own files.
if build_hooked && [[ -x .worlds/program ]]; then
    mv .worlds/program program
    touch .worlds/hooked
    exit 0
fi
rm -rf .worlds

# The target is the one bin/run.sh uses, so the build finds the standard
# library's parts in the cache the image ships.
# If this build works, the plain program stays, and bin/run-program.sh doesn't
# announce stdout per line.
zig build-exe -target x86_64-linux-musl -femit-bin=program main.zig
exit_code=$?

# Zig can leave a file behind when the build fails.
if (( exit_code != 0 )) && [[ -e program ]]; then
    rm program
fi
exit "${exit_code}"
