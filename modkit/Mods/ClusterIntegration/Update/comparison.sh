#!/bin/ksh
# CC BY-NC-SA 4.0. File comparison for the uninstaller, strongest tool first.
#
# A strong tool compares content (cmp, diff, a checksum, or an od byte hash).
# The MH2p image often has none of them (an e-tron on P2873 lacks cmp, diff,
# sum, cksum, md5sum and od), so the selector then falls back, like
# install.sh, to wc byte/line/word counts plus size, and finally to size
# alone. Refusing to uninstall on such a unit would leave the mod in place
# with no way back, so the weaker tiers are accepted and logged as such
# (CI_COMPARE_STRENGTH=strong|weak|size). Every tier must pass the same
# equal/different/truncated/missing probes before it is used.
ci_file_size() {
    typeset sz=""
    [[ -f "$1" ]] || return 1
    if ci_have wc; then sz=$(wc -c < "$1" 2>/dev/null | awk '{print $1}'); fi
    [[ "$sz" == +([0-9]) ]] || sz=$(ls -l "$1" 2>/dev/null | awk '{print $5}')
    [[ "$sz" == +([0-9]) ]] || return 1
    print -r -- "$sz"
}
ci_compare_with() { # KIND A B: 0 same, 1 different, 2 could not compare
    typeset kind=$1 a=$2 b=$3 ha hb rc
    case "$kind" in
        cmp)  cmp -s "$a" "$b"; rc=$?
              case $rc in 0|1) return $rc ;; *) return 2 ;; esac ;;
        diff) diff "$a" "$b" >/dev/null 2>&1; rc=$?
              case $rc in 0|1) return $rc ;; *) return 2 ;; esac ;;
        sha256sum|md5sum|cksum|sum)
            [[ -f "$a" && -f "$b" ]] || return 2
            ha=$("$kind" < "$a" 2>/dev/null) || return 2
            hb=$("$kind" < "$b" 2>/dev/null) || return 2 ;;
        od)
            [[ -f "$a" && -f "$b" ]] || return 2
            ha=$(od -An -v -tu1 "$a" 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) h = (h * 31 + $i) % 4294967296 } END { print NR ":" h + 0 }')
            hb=$(od -An -v -tu1 "$b" 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) h = (h * 31 + $i) % 4294967296 } END { print NR ":" h + 0 }') ;;
        wc)
            [[ -f "$a" && -f "$b" ]] || return 2
            ha=$(wc -l -w -c < "$a" 2>/dev/null | awk 'NF == 3 { print $1 "/" $2 "/" $3 }')
            hb=$(wc -l -w -c < "$b" 2>/dev/null | awk 'NF == 3 { print $1 "/" $2 "/" $3 }') ;;
        size)
            ha=$(ci_file_size "$a") || return 2
            hb=$(ci_file_size "$b") || return 2 ;;
        bundled) "$CI_COMPARE_BINARY" "$a" "$b"; rc=$?
              case $rc in 0|1) return $rc ;; *) return 2 ;; esac ;;
        *) return 2 ;;
    esac
    [[ -n "$ha" && -n "$hb" ]] || return 2
    [[ "$ha" == "$hb" ]] && return 0
    return 1
}
ci_compare_probe() {
    typeset kind=$1 a=$2 b=$3 short=$4 missing=$5
    ci_compare_with "$kind" "$a" "$a" || return 1
    ci_compare_with "$kind" "$a" "$b"
    [[ $? -eq 1 ]] || return 1
    ci_compare_with "$kind" "$a" "$short"
    [[ $? -eq 1 ]] || return 1
    ci_compare_with "$kind" "$a" "$missing"
    [[ $? -eq 2 ]] || return 1
    return 0
}
ci_compare_init() {
    typeset dir="$CI_RUN_DIR/compare-probe" tool a b short long other
    CI_COMPARE_TOOL=""
    CI_COMPARE_STRENGTH=""
    CI_COMPARE_BINARY="$MOD_PATH/qnx_file_equal"
    ci_run mkdir "$dir" || return 1
    a="$dir/a"; b="$dir/b"; short="$dir/short"; long="$dir/long"
    # b differs from a in content and in wc counts (one extra word).
    print -r -- 'probe-A' > "$a" || return 1
    # Same length on purpose, so a size-only comparator fails the strong tier.
    print -r -- 'probe B' > "$b" || return 1
    print -r -- 'probe-AA' > "$long" || return 1
    ci_run dd if="$a" of="$short" bs=1 count=6 || return 1
    for tool in cmp sha256sum md5sum cksum sum diff od; do
        ci_have "$tool" || continue
        if ci_compare_probe "$tool" "$a" "$b" "$short" "$dir/missing"; then
            CI_COMPARE_TOOL=$tool
            CI_COMPARE_STRENGTH=strong
            break
        fi
        ci_log "COMPARATOR_REJECTED $tool failed self-test"
    done
    if [[ -z "$CI_COMPARE_TOOL" && -f "$CI_COMPARE_BINARY" ]]; then
        # FAT may not support chmod although execution is already allowed.
        ci_run chmod 755 "$CI_COMPARE_BINARY" || ci_log "COMPARATOR_CHMOD_FAILED checking execution directly"
        if [[ -x "$CI_COMPARE_BINARY" ]] &&
           ci_compare_probe bundled "$a" "$b" "$short" "$dir/missing" &&
           [[ -f "$MOD_PATH/equal-a.bin" && -f "$MOD_PATH/equal-b.bin" ]] &&
           ci_compare_with bundled "$MOD_PATH/equal-a.bin" "$MOD_PATH/equal-a.bin"; then
            ci_compare_with bundled "$MOD_PATH/equal-a.bin" "$MOD_PATH/equal-b.bin"
            if [[ $? -eq 1 ]]; then
                ci_compare_with bundled "$MOD_PATH/equal-a.bin" "$dir/missing"
                if [[ $? -eq 2 ]]; then
                    CI_COMPARE_TOOL=bundled
                    CI_COMPARE_STRENGTH=strong
                fi
            fi
        fi
        [[ -n "$CI_COMPARE_TOOL" ]] || ci_log "COMPARATOR_REJECTED bundled helper $CI_COMPARE_BINARY failed self-test"
    fi
    if [[ -z "$CI_COMPARE_TOOL" ]]; then
        for tool in wc size; do
            [[ $tool == size ]] || ci_have "$tool" || continue
            other=$b; [[ $tool == size ]] && other=$long
            if ci_compare_probe "$tool" "$a" "$other" "$short" "$dir/missing"; then
                CI_COMPARE_TOOL=$tool
                if [[ $tool == wc ]]; then CI_COMPARE_STRENGTH=weak; else CI_COMPARE_STRENGTH=size; fi
                break
            fi
            ci_log "COMPARATOR_REJECTED $tool failed self-test"
        done
    fi
    [[ -n "$CI_COMPARE_TOOL" ]] || return 1
    ci_log "COMPARISON_TOOL=$CI_COMPARE_TOOL strength=$CI_COMPARE_STRENGTH binary=$CI_COMPARE_BINARY selftests=PASS"
    [[ $CI_COMPARE_STRENGTH == strong ]] || ci_log "COMPARISON_WEAK no content comparator on this unit; copies verified by $CI_COMPARE_TOOL only (install.sh does the same)"
    return 0
}
# Weak tiers compare counts, so a same-length change can pass; sizes are
# always checked first so even the wc tier never accepts a different length.
ci_compare() {
    typeset s1 s2
    if [[ $CI_COMPARE_STRENGTH != strong ]]; then
        s1=$(ci_file_size "$1") || return 2
        s2=$(ci_file_size "$2") || return 2
        [[ "$s1" == "$s2" ]] || return 1
    fi
    ci_compare_with "$CI_COMPARE_TOOL" "$1" "$2"
}
