#!/usr/bin/env bash

# Synopsis:
# Build the program in a folder once, so that bin/run-program.sh can run it.

# Arguments:
# $1: path to the folder that holds the program, with main.zig as its entry file

# Output:
# Leaves the program in the folder as "program".
# The compiler's output, error output and exit code.
# If a traced copy of main.zig builds as well, "program" is the traced build,
# which sends a @line_started event before each statement (see trace/rewrite.zig),
# and sends each print as a @stdout_written event with its line (see stdout/worlds_root.zig).

# Example:
# ./bin/build-program.sh path/to/program/folder/

# shellcheck source=bin/zig-cache.sh
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/zig-cache.sh"

if [[ -z "$1" ]]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

cd "$1" || exit 1

# Anything the cache step prints is about the runner, so it stays out of the
# compiler's error output.
use_writable_cache 2> /dev/null

# An earlier traced build is out of date.
rm -rf .worlds

# Builds the program in .worlds/, from a traced copy of main.zig with every
# line where it was, and with stdout/worlds_root.zig as its root, which sends
# what the program prints to the calls pipe with the printing line.
# Its compile errors would describe the inserted calls, so they stay out of the
# output: the student's errors come from a build of main.zig as it is.
build_worlds() {
    rm -rf .worlds
    mkdir .worlds || return
    cp ./*.zig "${runner_dir}"/stdout/*.zig .worlds/ || return
    if [[ "$1" != untraced ]]; then
        cp "${runner_dir}/trace/worlds_trace.zig" .worlds/ || return
        "${runner_dir}/bin/trace-rewrite" main.zig .worlds/main.zig "$1" || return
    fi
    zig build-exe -target x86_64-linux-musl -freference-trace=20 -femit-bin=.worlds/program .worlds/worlds_root.zig 2> .worlds/errors
}

# Uses the build in .worlds/ as the program.
# bin/run-program.sh announces the features of the build that worked.
use_worlds() {
    # A panic shows the source lines of the file it was built from, so they show the student's own.
    cp main.zig .worlds/main.zig
    mv .worlds/program program
    touch .worlds/hooked
}

# Each build takes about a second, so the traced copy is built first, and
# main.zig as it is only if that fails.
# The traced copy reads every variable it reports, so it compiles even when
# main.zig has an unused variable or parameter, which the compiler rejects.
# zig ast-check finds those errors in a few milliseconds, without a build.
if zig ast-check main.zig > /dev/null 2>&1 && build_worlds "" && [[ -x .worlds/program ]]; then
    touch .worlds/traced
    use_worlds
    exit 0
fi

# The target is the one bin/run.sh uses, so the build finds the standard
# library's parts in the cache the image ships.
compiler_output=$(mktemp)
zig build-exe -target x86_64-linux-musl -femit-bin=program main.zig 2> "${compiler_output}"
exit_code=$?
cat "${compiler_output}" >&2
if (( exit_code != 0 )) && [[ -n "${INTEROP_CALLS:-}" ]]; then
    awk -v mode=compile -f "${runner_dir}/bin/program_errors.awk" "${compiler_output}" > "${INTEROP_CALLS}"
fi
rm "${compiler_output}"

# Zig can leave a file behind when the build fails.
if (( exit_code != 0 )) && [[ -e program ]]; then
    rm program
fi
if (( exit_code != 0 )); then
    rm -rf .worlds
    exit "${exit_code}"
fi

# The student's code builds, so the traced copy failed because of a call it added.
# The build is tried once more without the calls that set variables on the lines
# the compiler names, then once with the root and no tracing. If those fail too,
# the plain program stays.
blamed=$(grep -o 'main\.zig:[0-9]*' .worlds/errors 2> /dev/null | cut -d: -f2 | sort -un | tr '\n' ',')
if [[ -n "${blamed}" ]] && build_worlds "${blamed}" && [[ -x .worlds/program ]]; then
    touch .worlds/traced
elif ! build_worlds untraced; then
    rm -rf .worlds
fi
if [[ -x .worlds/program ]]; then
    use_worlds
fi
exit 0
