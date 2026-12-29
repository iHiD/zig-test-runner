#!/usr/bin/env bash

# Synopsis:
# Run the program that bin/build-program.sh built in a folder, once.

# Arguments:
# $1: path to the folder that holds the program

# Environment:
# INTEROP_CALLS and INTEROP_REPLIES are the paths of two named pipes, set by the caller.
# The program inherits them, and its library uses them to talk to the caller.

# Output:
# The program's output, error output and exit code.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [[ -z "$1" ]]; then
    echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
    exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    features='tests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line'
    # bin/build-program.sh leaves the plain program when a traced or hooked copy doesn't build.
    [[ -e "$1/.worlds/traced" ]] || features=${features/\\tprograms.executed_lines/}
    [[ -e "$1/.worlds/hooked" ]] || features=${features/\\tprograms.stdout_per_line/}
    printf '@launched\t%b\n' "${features}" >&9
fi

runner_dir=$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")

cd "$1" || exit 1

if [[ ! -x program ]]; then
    echo "There is no built program in $1. Run bin/build-program.sh first." >&2
    exit 1
fi

# The program's error output goes through a file, so a panic can be read from it.
# Only the end of a long error output is kept. When the caller stops the program with TERM,
# this script and the tail outlive it, so what the program wrote still reaches the error output.
# The braces keep bash's own report of a program that a signal ended, such as "Aborted", out of the error output.
error_output=$(mktemp)
trap true TERM
{ ./program 2> >(trap '' TERM; exec tail -c 1048576 > "${error_output}"); } 2> /dev/null
exit_code=$?
wait $!
cat "${error_output}" >&2

if (( exit_code != 0 && exit_code != 143 )) && [[ -n "${INTEROP_CALLS:-}" ]]; then
    # The paths in a panic's trace start with the folder the program is in, and the
    # .worlds/ folder it was built in, which the caller doesn't need.
    sed "s|$(pwd -P)/||g; s|\.worlds/||g" "${error_output}" | awk -v mode=runtime -f "${runner_dir}/bin/program_errors.awk" >&9
fi
rm "${error_output}"
exit "${exit_code}"
