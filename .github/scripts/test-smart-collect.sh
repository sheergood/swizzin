#!/bin/bash
# scripts/panel-smart-collect with a fake smartctl (run as root):
#   - a disk that hangs is given up on after the time limit and keeps its last good file
#   - a controller scan that hangs keeps the RAID disks' files instead of forgetting them
#   - disk 0 on two controllers gets a file each; the old single-controller name is cleaned up
#   - a disk seen both as /dev/sdX and behind the controller is listed once
#   - folder 0750, files 0640 (old 0644 files fixed), root:swizzin, root alone without the swizzin group
set -u
[[ $EUID -eq 0 ]] || { echo "skip: needs root"; exit 0; }
here=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
made_group=0
cleanup() {
    rm -rf "$tmp"
    [[ $made_group == 1 ]] && groupdel swizzin
}
trap cleanup EXIT
export FAKE=$tmp SWZ_SMART_DIR=$tmp/smart SWZ_SYSBLOCK=$tmp/sys SWZ_SMART_TIMEOUT=1
mkdir -p "$tmp/bin" "$tmp/sys/sda/device" "$tmp/sys/sdb/device" "$tmp/sys/loop0" "$tmp/smart"
cat > "$tmp/bin/smartctl" << 'EOF'
#!/bin/bash
args="$*"
if [[ $args == *--scan-open* ]]; then
    [[ -e $FAKE/scan-hangs ]] && exec sleep 30
    echo "/dev/bus/0 -d megaraid,0 # /dev/bus/0 [megaraid_disk_00], SCSI device"
    echo "/dev/bus/1 -d megaraid,0 # /dev/bus/1 [megaraid_disk_00], SCSI device"
    echo "/dev/bus/2 -d megaraid,5 # /dev/bus/2 [megaraid_disk_05], SCSI device"
    echo "/dev/sdc -d sat # /dev/sdc [SAT], ATA device"
    exit 0
fi
case $args in
    *"megaraid,0 /dev/bus/0") serial=RAID-A ;;
    *"megaraid,0 /dev/bus/1") serial=RAID-B ;;
    *"megaraid,5 /dev/bus/2") serial=S-SDA ;;        # the same disk as /dev/sda (JBOD)
    *" /dev/sda") serial=S-SDA ;;
    *" /dev/sdb")
        [[ -e $FAKE/sdb-hangs ]] && exec sleep 30
        serial=S-SDB ;;
    *) exit 2 ;;
esac
printf '{\n  "serial_number": "%s",\n  "temperature": {\n    "current": 35\n  }\n}\n' "$serial"
EOF
chmod 755 "$tmp/bin/smartctl"
export PATH="$tmp/bin:$PATH"

fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
has() { grep -q "\"serial_number\": \"$2\"" "$tmp/smart/$1.json" 2> /dev/null; }
mode() { stat -c '%a %U:%G' "$1"; }
collect() {
    local start=$SECONDS
    timeout 120 bash "$here/scripts/panel-smart-collect"
    took=$((SECONDS - start))
}

for f in sdb hw-megaraid-0 gone; do
    printf '{\n  "serial_number": "OLD-%s"\n}\n' "$f" > "$tmp/smart/$f.json"
    chmod 644 "$tmp/smart/$f.json"
done
chmod 755 "$tmp/smart"
touch "$tmp/sdb-hangs"
getent group swizzin > /dev/null || { groupadd swizzin && made_group=1; }
collect
check "a hanging disk doesn't hold the run up ($took s)" "[[ $took -lt 15 ]]"
check "the hanging disk keeps its last good file" "has sdb OLD-sdb"
check "the other disk is read" "has sda S-SDA"
check "two controllers' disk 0 each get a file" "has hw-bus-0-megaraid-0 RAID-A && has hw-bus-1-megaraid-0 RAID-B"
check "the old single-controller name is cleaned up" "[[ ! -e $tmp/smart/hw-megaraid-0.json ]]"
check "a removed disk is forgotten" "[[ ! -e $tmp/smart/gone.json ]]"
check "a disk seen twice is listed once" "[[ ! -e $tmp/smart/hw-bus-2-megaraid-5.json ]]"
check "no temporary files left" "[[ -z \$(find '$tmp/smart' -name '.*' -type f) ]]"
check "folder 0750 root:swizzin" "[[ \$(mode '$tmp/smart') == '750 root:swizzin' ]]"
check "new and old files 0640 root:swizzin" \
    "[[ \$(for f in '$tmp'/smart/*.json; do mode \"\$f\"; done | sort -u) == '640 root:swizzin' ]]"

rm -f "$tmp/sdb-hangs"
touch "$tmp/scan-hangs"
collect
check "a hanging controller scan doesn't hold the run up ($took s)" "[[ $took -lt 15 ]]"
check "a hanging controller scan keeps the RAID disks' files" "has hw-bus-0-megaraid-0 RAID-A && has hw-bus-1-megaraid-0 RAID-B"
check "the disk that answers again is read" "has sdb S-SDB"

if [[ $made_group == 1 ]]; then
    groupdel swizzin && made_group=0
    collect
    check "without the swizzin group: root alone" \
        "[[ \$(mode '$tmp/smart') == '750 root:root' && \$(for f in '$tmp'/smart/*.json; do mode \"\$f\"; done | sort -u) == '640 root:root' ]]"
fi
exit $fail
