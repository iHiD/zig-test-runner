# Synopsis:
# Turn the errors in Zig's output into error_raised and error_frame_added events, one per line on the output.

# Usage:
# awk -v mode=compile -f bin/program_errors.awk compiler-output
#   One event for each error that zig build-exe printed, such as
#   main.zig:6:9: error: root source file struct 'maze' has no member named 'jump'
# awk -v mode=runtime -f bin/program_errors.awk error-output
#   The panic, or the error that main returned, then the places in main.zig that were running.

function escape(field) {
    gsub(/\\/, "\\\\", field)
    gsub(/\t/, "\\t", field)
    gsub(/\r/, "\\r", field)
    gsub(/\n/, "\\n", field)
    return field
}

function basename(path) {
    sub(/.*\//, "", path)
    return path
}

# file:line:column: in "main.zig:6:9: error: ..." or "/tmp/p/main.zig:5:17: 0x120039e in first (main.zig)"
function place(text, parts) {
    split(text, parts, ":")
}

mode == "compile" && /^[^ :]+\.zig:[0-9]+:[0-9]+: error: / {
    errors++
    place($0, parts)
    files[errors] = basename(parts[1])
    lines[errors] = parts[2]
    columns[errors] = parts[3]
    messages[errors] = substr($0, index($0, ": error: ") + 9)
    raws[errors] = $0
    in_error = 1
    next
}

mode == "compile" && (/^referenced by:/ || /^[^ :]+\.zig:[0-9]+:[0-9]+: (warning|error): /) {
    in_error = 0
}

mode == "compile" && in_error {
    raws[errors] = raws[errors] "\n" $0
}

mode == "compile" {
    output = output (output == "" ? "" : "\n") $0
    next
}

mode == "runtime" && /^thread [0-9]+ panic: / {
    error_type = "panic"
    message = substr($0, index($0, " panic: ") + 8)
    raw = $0
    frames = 0
    next
}

mode == "runtime" && /^error: [A-Za-z_][A-Za-z0-9_]*$/ {
    error_type = "error"
    message = substr($0, 8)
    raw = $0
    frames = 0
    next
}

mode == "runtime" && error_type != "" && /^[^ ]+\.zig:[0-9]+:[0-9]+: 0x[0-9a-f]+ in / {
    raw = raw "\n" $0
    place($0, parts)
    if (basename(parts[1]) == "main.zig") {
        name = $0
        sub(/^.* in /, "", name)
        sub(/ \([^()]*\)$/, "", name)
        sub(/^main\./, "", name)
        frames++
        frame_lines[frames] = parts[2]
        frame_names[frames] = name
    }
    next
}

mode == "runtime" && error_type != "" {
    raw = raw "\n" $0
}

END {
    if (mode == "compile") {
        for (i = 1; i <= errors; i++) {
            raw = raws[i]
            sub(/\n+$/, "", raw)
            print "@error_raised\tcompile\t" lines[i] "\t\t" escape(messages[i]) "\tfile\t" escape(files[i]) "\tstart_column\t" columns[i] "\traw\t" escape(raw)
        }
        if (errors == 0 && output != "") print "@error_raised\tcompile\t\t\t" escape(output)
    }
    if (mode == "runtime" && error_type != "") {
        sub(/\n+$/, "", raw)
        line = frames > 0 ? frame_lines[1] : ""
        event = "@error_raised\truntime\t" line "\t" error_type "\t" escape(message)
        if (frames > 0) event = event "\tfile\tmain.zig"
        print event "\traw\t" escape(raw)
        for (i = 1; i <= frames; i++) {
            print "@error_frame_added\t" frame_lines[i] "\tmain.zig\t" escape(frame_names[i])
        }
    }
}
