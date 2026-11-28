#!/usr/bin/env bash
set -u
SCR="$1"; REPO="$2"
STUBS="$SCR/stubs"; mkdir -p "$STUBS"
printf '#!/bin/sh\nexit 0\n' > "$STUBS/slay"; printf '#!/bin/sh\nexit 0\n' > "$STUBS/mount"; chmod +x "$STUBS"/*
export PATH="$STUBS:$PATH"
reset_tree() {
    rm -rf /mnt/app
    mkdir -p /mnt/app/armle/usr/bin /mnt/app/eso/hmi/lsd/jars /mnt/app/eso/bin/apps
    printf '\177ELFGALBIN\n' > /mnt/app/eso/bin/apps/gal; printf '\177ELFDIOBIN\n' > /mnt/app/eso/bin/apps/dio_manager
    chmod 755 /mnt/app/eso/bin/apps/*
    printf '#!/bin/sh\nprintf "%%060d%%s\\n" 0 "$FAKE_RELEASE"\n' > /mnt/app/armle/usr/bin/pc; chmod 755 /mnt/app/armle/usr/bin/pc
    # stock HMI jar carrying the Porsche-side class the preflight looks for
    rm -rf "$SCR/fakejars"; mkdir -p "$SCR/fakejars/de/audi/app/car/adi/legacy/sportchrono"; echo y > "$SCR/fakejars/de/audi/app/car/adi/legacy/sportchrono/StorageMountHandler.class"
    (cd "$SCR/fakejars" && zip -q /mnt/app/eso/hmi/lsd/jars/de.audi.app.car.jar de/audi/app/car/adi/legacy/sportchrono/StorageMountHandler.class)
}
make_sd() {
    rm -rf "$SCR/fakesd"; mkdir -p "$SCR/fakesd/Mods/ClusterIntegration"
    cp -r "$REPO/modkit/Mods/ClusterIntegration/Update" "$SCR/fakesd/Mods/ClusterIntegration/"
    for f in ClusterIntegration_vTEST.jar cluster gal_cluster.so dio_cluster.so cluster_config.json; do printf 'payload %s\n' "$f" > "$SCR/fakesd/Mods/ClusterIntegration/Update/$f"; done
    mkdir -p "$SCR/fakesd/Mods/ClusterIntegration/Update/aa_only"; printf 'payload aa jar\n' > "$SCR/fakesd/Mods/ClusterIntegration/Update/aa_only/ClusterIntegration_vTEST_aa.jar"; printf 'payload aa cluster\n' > "$SCR/fakesd/Mods/ClusterIntegration/Update/aa_only/cluster"
}
export MOD_PATH="$SCR/fakesd/Mods/ClusterIntegration/Update"
gate_case() { # name release force expect
    reset_tree; make_sd; [[ "$3" == 1 ]] && touch "$SCR/fakesd/Mods/ClusterIntegration/force_install.txt"
    export FAKE_RELEASE="$2"; out=$(mksh "$MOD_PATH/install.sh" 2>&1); rc=$?
    inst=0; [[ ( -f /mnt/app/eso/hmi/lsd/jars/ClusterIntegration_vTEST.jar || -f /mnt/app/eso/hmi/lsd/jars/ClusterIntegration_vTEST_aa.jar ) && -f /mnt/app/eso/bin/apps/gal.real ]] && inst=1
    printf '%-34s rc=%s installed=%s expected=%s %s\n' "$1" "$rc" "$inst" "$4" "$([[ $inst == $4 ]] && echo PASS || echo FAIL)"
    echo "$out" | grep -E "Head unit|Aborting|EXPERIMENTAL|WARNING|OK, installing|ERROR|Backups:|Rollback:" | sed 's/^/    | /'
}
gate_case "AU user string P2873"      "MH2p_ER_AUG35_P2873" 0 1
gate_case "AU out-of-range P2210"     "MH2p_ER_AUG35_P2210" 0 0
gate_case "AU out-of-range +force"    "MH2p_ER_AUG35_P2210" 1 1
gate_case "AU 26xx"                   "MH2p_ER_AUG36_P2650" 0 1
gate_case "PO in-range (regression)"  "MH2p_US_PO416_P2870" 0 1
gate_case "VW abort (regression)"     "MH2p_ER_VW416_P2870" 0 0

echo "=== manifest after install ==="; cat "$MOD_PATH/Backup/manifest.txt" | sed 's/^/    | /'
echo "=== Backup dir ==="; ls "$MOD_PATH/Backup" | sed 's/^/    | /'

echo "=== uninstall fallback: .real deleted, wrapper in place, SD backup present ==="
reset_tree; make_sd; export FAKE_RELEASE="MH2p_ER_AUG35_P2873"; mksh "$MOD_PATH/install.sh" >/dev/null 2>&1
rm -f /mnt/app/eso/bin/apps/gal.real
out=$(mksh "$MOD_PATH/uninstall.sh" 2>&1); rc=$?
[[ "$(cat /mnt/app/eso/bin/apps/gal)" == $'\177ELFGALBIN' && ! -f /mnt/app/eso/bin/apps/gal.real && ! -f /mnt/app/eso/hmi/lsd/jars/ClusterIntegration_vTEST.jar && ! -f /mnt/app/eso/hmi/lsd/jars/ClusterIntegration_vTEST_aa.jar ]] && echo "fallback restore                   rc=$rc PASS" || echo "fallback restore                   rc=$rc FAIL"
echo "$out" | grep -E "restore original|ERROR|skip restore" | sed 's/^/    | /'

echo "=== uninstall with wrapper but no backups anywhere -> ERROR, wrapper left untouched ==="
reset_tree; make_sd; mksh "$MOD_PATH/install.sh" >/dev/null 2>&1
rm -f /mnt/app/eso/bin/apps/gal.real "$MOD_PATH/Backup/gal.real"
out=$(mksh "$MOD_PATH/uninstall.sh" 2>&1); rc=$?
log=$(ls -td "$SCR/fakesd/Logs/ClusterIntegration"/rollback-* | head -1)/commands.log
head -1 /mnt/app/eso/bin/apps/gal | grep -q '#!/bin/ksh' && [[ $rc -ne 0 ]] && grep -qi "cannot restore gal" "$log" && echo "no-backup error path               PASS" || echo "no-backup error path               FAIL"
echo "$out" | grep -E "ERROR" | sed 's/^/    | /'

echo "=== rollback.sh (no MOD_PATH in env) ==="
reset_tree; make_sd; mksh "$MOD_PATH/install.sh" >/dev/null 2>&1
sed -i "s|exec /bin/ksh |exec $(command -v mksh) |" "$SCR/fakesd/Mods/ClusterIntegration/Update/rollback.sh"
( unset MOD_PATH; cd /; out=$(mksh "$SCR/fakesd/Mods/ClusterIntegration/Update/rollback.sh" 2>&1); rc=$?
  [[ "$(cat /mnt/app/eso/bin/apps/gal)" == $'\177ELFGALBIN' && "$(cat /mnt/app/eso/bin/apps/dio_manager)" == $'\177ELFDIOBIN' && ! -f /mnt/app/eso/hmi/lsd/jars/ClusterIntegration_vTEST.jar && ! -d /mnt/app/eso/bin/apps/cluster ]] && echo "rollback.sh                        rc=$rc PASS" || echo "rollback.sh                        rc=$rc FAIL"
  echo "$out" | grep -E "Head unit|restore original|remove:|rmdir" | sed 's/^/    | /' )
echo "=== manifest tail ==="; tail -6 "$MOD_PATH/Backup/manifest.txt" | sed 's/^/    | /'

echo "=== re-install after rollback (fresh .real, idempotent) ==="
out=$(mksh "$MOD_PATH/install.sh" 2>&1); mksh "$MOD_PATH/install.sh" 2>&1 | grep -c "skip identical" | sed 's/^/    | skip-identical on 2nd run: /'
[[ "$(cat /mnt/app/eso/bin/apps/gal.real)" == $'\177ELFGALBIN' ]] && echo "re-install preserves original      PASS" || echo "re-install preserves original      FAIL"

A=/mnt/app/eso/bin/apps
lastlog() { echo "$(ls -td "$SCR/fakesd/Logs/ClusterIntegration"/rollback-* | head -1)/commands.log"; }
echo "=== migration: leftover .real after a verified uninstall ==="
reset_tree; make_sd; export FAKE_RELEASE="MH2p_ER_AUG35_P2873"
mksh "$MOD_PATH/install.sh" >/dev/null 2>&1; mksh "$MOD_PATH/uninstall.sh" >/dev/null 2>&1
[[ -f $A/gal.real && "$(cat $A/gal)" == $'\177ELFGALBIN' ]] && echo "uninstall keeps gal.real by stock gal PASS" || echo "uninstall keeps gal.real by stock gal FAIL"
printf '\177ELFGALBIN-NEW\n' > $A/gal                 # the firmware changed gal since
printf '\177ELFDIO-OLD\n' > $A/dio_manager.real       # left over from an older install
out=$(mksh "$MOD_PATH/install.sh" 2>&1)
st=$(ls "$MOD_PATH/Backup" | grep '^gal\.real\.stale\.' | head -1)
[[ "$(cat $A/gal.real)" == $'\177ELFGALBIN-NEW' && "$(head -1 $A/gal)" == '#!/bin/ksh' && -n "$st" && "$(cat "$MOD_PATH/Backup/$st")" == $'\177ELFGALBIN' ]] && echo "$out" | grep -q "leftover .real:    $A/gal.real (differs from the program on the unit)" \
  && echo "install: stale gal.real kept on card, current gal swapped PASS" || { echo "install: stale gal.real migration FAIL"; echo "$out" | grep -E 'leftover|ERROR|preserve' | sed 's/^/    | /'; }
st=$(ls "$MOD_PATH/Backup" | grep '^dio_manager\.real\.stale\.' | head -1)
[[ "$(cat $A/dio_manager)" == $'\177ELFDIOBIN' && ! -f $A/dio_manager.real && -n "$st" ]] && echo "$out" | grep -q 'carplay hook:      OFF' \
  && echo "install: leftover dio_manager.real never copied over stock (hook off) PASS" || echo "install: leftover dio_manager.real (hook off) FAIL"
grep -q "migrate $A/gal.real stale=" "$MOD_PATH/Backup/manifest.txt" && echo "install: migration recorded in manifest PASS" || echo "install: migration recorded in manifest FAIL"
mksh "$MOD_PATH/uninstall.sh" >/dev/null 2>&1
[[ "$(cat $A/gal)" == $'\177ELFGALBIN-NEW' ]] && echo "uninstall restores the current original PASS" || echo "uninstall restores the current original FAIL"
printf '\177ELFGALBIN-NEWER\n' > $A/gal; mksh "$MOD_PATH/uninstall.sh" >/dev/null 2>&1
[[ "$(cat $A/gal)" == $'\177ELFGALBIN-NEWER' ]] && grep -q 'RESTORE_SKIP name=gal already_a_program leftover_real=yes' "$(lastlog)" \
  && echo "uninstall never copies a leftover .real over stock PASS" || echo "uninstall never copies a leftover .real over stock FAIL"

echo "=== migration: timestamp-named card backups -> run ids ==="
reset_tree; make_sd; mksh "$MOD_PATH/install.sh" >/dev/null 2>&1
printf 'legacy copy\n' > "$MOD_PATH/Backup/cluster.removed.20260101_120000"
echo "20260101_120000 remove $A/cluster/cluster backup=$MOD_PATH/Backup/cluster.removed.20260101_120000" >> "$MOD_PATH/Backup/manifest.txt"
cp "$MOD_PATH/Backup/manifest.txt" "$SCR/manifest.orig"
mksh "$MOD_PATH/uninstall.sh" >/dev/null 2>&1
nw=$(cd "$MOD_PATH/Backup" && grep -l 'legacy copy' cluster.removed.* 2>/dev/null | head -1)
[[ ! -e "$MOD_PATH/Backup/cluster.removed.20260101_120000" && "$nw" == cluster.removed.rollback-* ]] && grep -q "^20260101_120000 remove $A/cluster/cluster backup=$MOD_PATH/Backup/$nw\$" "$MOD_PATH/Backup/manifest.txt" \
  && echo "card: copy renamed, manifest follows    PASS" || { echo "card: copy renamed, manifest follows    FAIL ($nw)"; grep 20260101 "$MOD_PATH/Backup/manifest.txt" | sed 's/^/    | /'; }
cmp -s "$SCR/manifest.orig" "$MOD_PATH/Backup/manifest.legacy.txt" && grep -q " migrate $MOD_PATH/Backup/cluster.removed.20260101_120000 renamed=" "$MOD_PATH/Backup/manifest.txt" \
  && echo "card: manifest.legacy.txt + migrate line PASS" || echo "card: manifest.legacy.txt + migrate line FAIL"
mksh "$MOD_PATH/install.sh" >/dev/null 2>&1; mksh "$MOD_PATH/uninstall.sh" >/dev/null 2>&1
grep -q 'MIGRATE_NONE' "$(lastlog)" && cmp -s "$SCR/manifest.orig" "$MOD_PATH/Backup/manifest.legacy.txt" && echo "card: second run finds nothing, legacy kept PASS" || echo "card: second run FAIL"
rm -rf /mnt/app
