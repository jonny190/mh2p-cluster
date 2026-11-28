#!/bin/ksh
# CC BY-NC-SA 4.0. Card backup conversion for uninstall.sh (sourced).
#
# Uninstallers before #25, and install.sh still today, name the copies they
# take before removing a file Backup/NAME.removed.YYYYMMDD_HHMMSS (or
# NAME.wrapper.removed.<ts>). That date comes from a clock that can be at
# 1970 on the unit, so names collide and do not sort. Every uninstall renames
# such files to the run-id scheme (NAME.removed.<run-id>-<n>), rewrites the
# backup= paths in Backup/manifest.txt that point at them, and records each
# rename as a "migrate" line. Only names ending in exactly that timestamp
# form are touched, so a second run finds nothing; the installer's
# NAME.original.<ts> / NAME.backup.<ts> copies keep their names.
#
# The manifest as first found is kept as Backup/manifest.legacy.txt, and each
# run's starting manifest in its log folder. A failure never blocks the
# uninstall: it is logged and whatever is left is converted next time.
CI_LEGACY_TS='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]'
ci_legacy_backups() { # prints the basenames of legacy-named copies in Backup/
    typeset f
    for f in "$BACKUP_DIR"/*.removed.*; do
        [[ -f "$f" ]] || continue
        case "${f##*/}" in
            *.removed.$CI_LEGACY_TS) print -r -- "${f##*/}" ;;
        esac
    done
}
ci_lines() { awk 'END { print NR }' "$1" 2>/dev/null; }
ci_migrate_card() { # MODE: check | apply
    typeset mode=$1 list="$CI_RUN_DIR/migrate-legacy.txt" map="$CI_RUN_DIR/migrate-map.txt"
    typeset old new stamp n=0 failed=0 before after
    ci_legacy_backups > "$list" || { ci_log 'MIGRATE_WARN cannot list Backup/'; return 1; }
    n=$(ci_lines "$list")
    if [[ "${n:-0}" -eq 0 ]]; then
        ci_log 'MIGRATE_NONE no timestamp-named backups on the card'
        return 0
    fi
    if [[ $mode == check ]]; then
        ci_log "MIGRATE_PENDING files=$n (renamed to run ids by the next uninstall)"
        return 0
    fi
    : > "$map" || return 1
    n=0
    while IFS= read -r old; do
        [[ -n "$old" ]] || continue
        stamp=$(ci_stamp) || { failed=1; break; }
        new="${old%.removed.*}.removed.$stamp"
        [[ ! -e "$BACKUP_DIR/$new" ]] || { ci_log "MIGRATE_WARN $new exists; $old left"; failed=1; continue; }
        if ci_run mv "$BACKUP_DIR/$old" "$BACKUP_DIR/$new"; then
            print -r -- "$old $new" >> "$map"
            n=$((n + 1))
        else
            ci_log "MIGRATE_WARN rename failed; $old left"
            failed=1
            break
        fi
    done < "$list"
    if [[ -f "$MANIFEST" && -s "$map" ]]; then
        ci_run cp "$MANIFEST" "$CI_RUN_DIR/manifest-before-migration.txt" || failed=1
        if [[ ! -f "$BACKUP_DIR/manifest.legacy.txt" ]]; then
            ci_run cp "$MANIFEST" "$BACKUP_DIR/manifest.legacy.txt" && same "$MANIFEST" "$BACKUP_DIR/manifest.legacy.txt" || {
                ci_log 'MIGRATE_WARN cannot keep manifest.legacy.txt; manifest left as it is'
                rm -f "$BACKUP_DIR/manifest.legacy.txt" 2>/dev/null
                return 1
            }
        fi
        # "/old" followed by a space or the end of the line becomes "/new";
        # names are matched without their folder, so a card mounted under
        # another path than at install time is converted too.
        awk -v mapf="$map" '
            BEGIN { while ((getline l < mapf) > 0) { s = index(l, " "); if (s) { k++; o[k] = "/" substr(l, 1, s - 1); w[k] = "/" substr(l, s + 1) } } }
            {
                line = $0
                for (i = 1; i <= k; i++) {
                    p = index(line, o[i])
                    if (p) {
                        e = p + length(o[i])
                        c = substr(line, e, 1)
                        if (c == "" || c == " ") line = substr(line, 1, p - 1) w[i] substr(line, e)
                    }
                }
                print line
            }' "$MANIFEST" > "$MANIFEST.new"
        before=$(ci_lines "$MANIFEST"); after=$(ci_lines "$MANIFEST.new")
        if [[ -n "$before" && "$before" == "$after" ]] && ci_run mv "$MANIFEST.new" "$MANIFEST"; then
            ci_log "MIGRATE_MANIFEST lines=$after backup= paths follow the renames"
        else
            ci_log "MIGRATE_WARN manifest rewrite did not verify (lines $before -> $after); manifest left as it is"
            rm -f "$MANIFEST.new" 2>/dev/null
            failed=1
        fi
    fi
    while read -r old new; do
        note "migrate $BACKUP_DIR/$old renamed=$BACKUP_DIR/$new" || :
    done < "$map"
    ci_log "MIGRATE_DONE files=$n failed=$failed"
    [[ $failed -eq 0 ]]
}
