# Read native prg=fsc output and publish its shell samples and measured cutoffs.
function numeric(value) {
    return value ~ /^[-+]?([0-9]+([.][0-9]*)?|[.][0-9]+)([Ee][-+]?[0-9]+)?$/
}

function crossing_status(threshold, reported,    i, found, all_above) {
    all_above = 1
    for (i = 1; i <= samples; i++) {
        if (correlation[i] < threshold) all_above = 0
        # Native get_resolution reports the above-threshold shell of the bracket.
        if (i > 1 && correlation[i-1] >= threshold && correlation[i] < threshold) {
            if (reported > 0 && resolution[i-1] == reported) return "crossed"
            found = 1
        }
    }
    if (all_above) return "above_threshold_through_endpoint"
    if (found && reported > 0) return "unverified_native_resolution"
    return "no_downward_crossing_in_sampled_range"
}

/RESOLUTION:/ && /CORRELATION:/ {
    value = $0
    sub(/^.*RESOLUTION:[[:space:]]*/, "", value)
    split(value, fields, /[[:space:]]+/)
    if (!numeric(fields[1]) || fields[1] <= 0 || !numeric($NF)) {
        invalid = 1
        next
    }
    resolution[++samples] = fields[1] + 0
    correlation[samples] = $NF + 0
    if (samples == 1 || resolution[samples] < endpoint) endpoint = resolution[samples]
    rows[samples] = fields[1] "," $NF
}

/RESOLUTION AT FSC=0[.]500 DETERMINED TO:/ { fsc05 = $NF }
/RESOLUTION AT FSC=0[.]143 DETERMINED TO:/ { fsc0143 = $NF }

END {
    if (invalid || samples < 2 || !numeric(fsc05) || !numeric(fsc0143) || fsc05 < 0 || fsc0143 < 0) exit 1
    print "resolution_angstrom,fsc" > csv
    for (i = 1; i <= samples; i++) print rows[i] > csv
    close(csv)
    state05 = crossing_status(0.5, fsc05 + 0)
    state0143 = crossing_status(0.143, fsc0143 + 0)
    printf "%s|%s|%s|%s|%s\n", (state05 == "crossed" ? fsc05 : ""), \
        (state0143 == "crossed" ? fsc0143 : ""), state05, state0143, endpoint
}
