#!/usr/bin/env bash
# =============================================================================
# linux_health_check.sh
# Automated Linux server health check — CPU, memory, disk, and critical services.
# Logs results and sends an alert email if any threshold is breached.
# =============================================================================

set -euo pipefail

# ──────────────────────────────────────────────
# CONFIGURATION — edit these values
# ──────────────────────────────────────────────

REPORT_DIR="/var/log/health_checks"
LOG_FILE="${REPORT_DIR}/health_$(date +%Y%m%d_%H%M%S).log"
ALERT_EMAIL="ops-team@example.com"         # Set to "" to disable email alerts
HOSTNAME_LABEL="$(hostname -f)"

# Thresholds (percentages / values)
CPU_THRESHOLD=85       # Alert if CPU usage >= this %
MEM_THRESHOLD=90       # Alert if memory usage >= this %
DISK_THRESHOLD=85      # Alert if any mount point >= this % full
LOAD_MULTIPLIER=2      # Alert if load avg > (CPUs * this multiplier)

# Services to verify are running (add/remove as needed)
CRITICAL_SERVICES=(
    "sshd"
    "nginx"
    "mysql"
    "cron"
    # "postgresql"
    # "redis"
    # "docker"
)

# ──────────────────────────────────────────────
# COLOUR CODES (stripped in log file via tee)
# ──────────────────────────────────────────────
RED='\033[0;31m'
YLW='\033[0;33m'
GRN='\033[0;32m'
BLU='\033[0;34m'
NC='\033[0m'   # No colour

# ──────────────────────────────────────────────
# GLOBALS
# ──────────────────────────────────────────────
ALERT=0          # Flip to 1 if any threshold is breached
ALERT_MSGS=()    # Accumulate alert messages

# ──────────────────────────────────────────────
# HELPERS
# ──────────────────────────────────────────────

section() { echo -e "\n${BLU}━━━  $1  ━━━${NC}"; }
ok()      { echo -e "  ${GRN}[OK ]${NC}  $*"; }
warn()    { echo -e "  ${YLW}[WARN]${NC} $*"; ALERT=1; ALERT_MSGS+=("$*"); }
fail()    { echo -e "  ${RED}[FAIL]${NC} $*"; ALERT=1; ALERT_MSGS+=("$*"); }
info()    { echo -e "        $*"; }

# ──────────────────────────────────────────────
# SETUP
# ──────────────────────────────────────────────

mkdir -p "${REPORT_DIR}"

# Redirect all output to both terminal and log file
exec > >(tee -a "${LOG_FILE}") 2>&1

echo "============================================================"
echo " Linux Health Check — ${HOSTNAME_LABEL}"
echo " Run at : $(date)"
echo "============================================================"

# ──────────────────────────────────────────────
# 1. SYSTEM INFO
# ──────────────────────────────────────────────

section "SYSTEM INFO"
info "OS       : $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"')"
info "Kernel   : $(uname -r)"
info "Uptime   : $(uptime -p)"
info "Users    : $(who | wc -l) logged in"
info "Date/Time: $(date)"

# ──────────────────────────────────────────────
# 2. CPU
# ──────────────────────────────────────────────

section "CPU"

NUM_CPUS=$(nproc)
info "CPU cores: ${NUM_CPUS}"

# CPU usage via /proc/stat (two snapshots, 1 s apart)
read -r cpu1_user cpu1_nice cpu1_sys cpu1_idle cpu1_rest \
    < <(grep '^cpu ' /proc/stat | awk '{print $2,$3,$4,$5,$6+$7+$8+$9+$10}')
sleep 1
read -r cpu2_user cpu2_nice cpu2_sys cpu2_idle cpu2_rest \
    < <(grep '^cpu ' /proc/stat | awk '{print $2,$3,$4,$5,$6+$7+$8+$9+$10}')

IDLE_DELTA=$(( cpu2_idle  - cpu1_idle ))
TOTAL_DELTA=$(( (cpu2_user + cpu2_nice + cpu2_sys + cpu2_idle + cpu2_rest) \
              - (cpu1_user + cpu1_nice + cpu1_sys + cpu1_idle + cpu1_rest) ))
CPU_USAGE=$(( 100 * (TOTAL_DELTA - IDLE_DELTA) / TOTAL_DELTA ))

info "CPU usage: ${CPU_USAGE}%  (threshold: ${CPU_THRESHOLD}%)"

if (( CPU_USAGE >= CPU_THRESHOLD )); then
    warn "CPU usage is HIGH: ${CPU_USAGE}%"
    info "Top 5 CPU consumers:"
    ps aux --sort=-%cpu | awk 'NR==1 || NR<=6 {printf "        %-10s %5s %5s %s\n",$1,$3,$4,$11}'
else
    ok "CPU usage: ${CPU_USAGE}%"
fi

# Load average
LOAD_1=$(uptime | awk -F'load average:' '{print $2}' | cut -d, -f1 | tr -d ' ')
LOAD_LIMIT=$(echo "${NUM_CPUS} * ${LOAD_MULTIPLIER}" | bc)
info "Load avg (1m): ${LOAD_1}  (limit: ${LOAD_LIMIT})"
if (( $(echo "${LOAD_1} > ${LOAD_LIMIT}" | bc -l) )); then
    warn "Load average is HIGH: ${LOAD_1} (limit ${LOAD_LIMIT})"
else
    ok "Load average: ${LOAD_1}"
fi

# ──────────────────────────────────────────────
# 3. MEMORY
# ──────────────────────────────────────────────

section "MEMORY"

MEM_TOTAL=$(grep MemTotal /proc/meminfo | awk '{print $2}')
MEM_AVAIL=$(grep MemAvailable /proc/meminfo | awk '{print $2}')
MEM_USED=$(( MEM_TOTAL - MEM_AVAIL ))
MEM_PCT=$(( 100 * MEM_USED / MEM_TOTAL ))

MEM_TOTAL_MB=$(( MEM_TOTAL / 1024 ))
MEM_USED_MB=$(( MEM_USED  / 1024 ))
MEM_AVAIL_MB=$(( MEM_AVAIL / 1024 ))

info "Total     : ${MEM_TOTAL_MB} MB"
info "Used      : ${MEM_USED_MB} MB  (${MEM_PCT}%)"
info "Available : ${MEM_AVAIL_MB} MB"

if (( MEM_PCT >= MEM_THRESHOLD )); then
    warn "Memory usage is HIGH: ${MEM_PCT}%"
    info "Top 5 memory consumers:"
    ps aux --sort=-%mem | awk 'NR==1 || NR<=6 {printf "        %-10s %5s %5s %s\n",$1,$3,$4,$11}'
else
    ok "Memory usage: ${MEM_PCT}%"
fi

# Swap
SWAP_TOTAL=$(grep SwapTotal /proc/meminfo | awk '{print $2}')
SWAP_FREE=$(grep SwapFree  /proc/meminfo  | awk '{print $2}')
if (( SWAP_TOTAL > 0 )); then
    SWAP_USED=$(( SWAP_TOTAL - SWAP_FREE ))
    SWAP_PCT=$(( 100 * SWAP_USED / SWAP_TOTAL ))
    info "Swap: ${SWAP_USED} kB used / ${SWAP_TOTAL} kB total  (${SWAP_PCT}%)"
    (( SWAP_PCT >= 50 )) && warn "Swap usage: ${SWAP_PCT}%" || ok "Swap usage: ${SWAP_PCT}%"
else
    info "Swap: not configured"
fi

# ──────────────────────────────────────────────
# 4. DISK
# ──────────────────────────────────────────────

section "DISK"

DISK_ALERT=0
while IFS= read -r line; do
    [[ "$line" == Filesystem* ]] && continue   # skip header
    MOUNT=$(echo "$line" | awk '{print $6}')
    USE=$(echo "$line"   | awk '{print $5}' | tr -d '%')
    SIZE=$(echo "$line"  | awk '{print $2}')
    AVAIL=$(echo "$line" | awk '{print $4}')
    info "Mount: ${MOUNT}  |  Used: ${USE}%  |  Size: ${SIZE}  |  Avail: ${AVAIL}"
    if (( USE >= DISK_THRESHOLD )); then
        warn "Disk ${MOUNT} usage is HIGH: ${USE}%"
        DISK_ALERT=1
    fi
done < <(df -h --output=source,size,used,avail,pcent,target -x tmpfs -x devtmpfs)

(( DISK_ALERT == 0 )) && ok "All disk mounts below ${DISK_THRESHOLD}%"

# Inode check
INODE_ALERT=0
while IFS= read -r line; do
    [[ "$line" == Filesystem* ]] && continue
    MOUNT=$(echo "$line" | awk '{print $6}')
    IUSE=$(echo "$line"  | awk '{print $5}' | tr -d '%')
    [[ "$IUSE" == "-" ]] && continue
    if (( IUSE >= DISK_THRESHOLD )); then
        warn "Inodes on ${MOUNT} HIGH: ${IUSE}%"
        INODE_ALERT=1
    fi
done < <(df -i --output=source,iused,ifree,ipcent,target -x tmpfs -x devtmpfs)

(( INODE_ALERT == 0 )) && ok "All inode usage within limits"

# ──────────────────────────────────────────────
# 5. CRITICAL SERVICES
# ──────────────────────────────────────────────

section "CRITICAL SERVICES"

for svc in "${CRITICAL_SERVICES[@]}"; do
    if systemctl is-active --quiet "${svc}" 2>/dev/null; then
        ok "Service running   : ${svc}"
    else
        # Service not active — check if it's even installed
        if systemctl list-unit-files "${svc}.service" &>/dev/null; then
            fail "Service NOT running: ${svc}"
        else
            info "Service not installed (skipped): ${svc}"
        fi
    fi
done

# ──────────────────────────────────────────────
# 6. NETWORK
# ──────────────────────────────────────────────

section "NETWORK"

# Show interface IPs
ip -brief addr show | while read -r iface state addrs; do
    info "${iface}  ${state}  ${addrs}"
done

# Failed network connections in the last hour (needs ss)
if command -v ss &>/dev/null; then
    ESTABLISHED=$(ss -tun state established | wc -l)
    info "Established connections: ${ESTABLISHED}"
fi

# ──────────────────────────────────────────────
# 7. RECENT AUTH FAILURES (last 20)
# ──────────────────────────────────────────────

section "AUTH / SECURITY"

if command -v lastb &>/dev/null; then
    FAIL_COUNT=$(lastb 2>/dev/null | wc -l)
    info "Failed login attempts (all time): ${FAIL_COUNT}"
    if (( FAIL_COUNT > 100 )); then
        warn "High number of failed logins: ${FAIL_COUNT}"
    else
        ok "Failed login count: ${FAIL_COUNT}"
    fi
fi

# Check for running SSH sessions
SSH_SESSIONS=$(who | grep -c pts || true)
info "Active SSH sessions: ${SSH_SESSIONS}"

# ──────────────────────────────────────────────
# 8. ZOMBIE PROCESSES
# ──────────────────────────────────────────────

section "PROCESSES"

TOTAL_PROCS=$(ps aux | wc -l)
ZOMBIE_PROCS=$(ps aux | awk '{print $8}' | grep -c '^Z$' || true)
info "Total processes  : ${TOTAL_PROCS}"
info "Zombie processes : ${ZOMBIE_PROCS}"

if (( ZOMBIE_PROCS > 5 )); then
    warn "High zombie process count: ${ZOMBIE_PROCS}"
else
    ok "Zombie processes: ${ZOMBIE_PROCS}"
fi

# ──────────────────────────────────────────────
# 9. SUMMARY & OPTIONAL EMAIL ALERT
# ──────────────────────────────────────────────

echo ""
echo "============================================================"
if (( ALERT == 0 )); then
    echo -e " ${GRN}All checks PASSED — ${HOSTNAME_LABEL} is healthy.${NC}"
else
    echo -e " ${RED}ALERT — ${HOSTNAME_LABEL} has issues:${NC}"
    for msg in "${ALERT_MSGS[@]}"; do
        echo -e "   ${YLW}•${NC} ${msg}"
    done

    # Send email alert if configured
    if [[ -n "${ALERT_EMAIL}" ]] && command -v mail &>/dev/null; then
        {
            echo "Server   : ${HOSTNAME_LABEL}"
            echo "Run at   : $(date)"
            echo ""
            echo "Issues detected:"
            for msg in "${ALERT_MSGS[@]}"; do
                echo "  • ${msg}"
            done
            echo ""
            echo "Full report: ${LOG_FILE}"
        } | mail -s "[ALERT] Health check failed on ${HOSTNAME_LABEL}" "${ALERT_EMAIL}"
        echo "  Alert email sent to ${ALERT_EMAIL}"
    fi
fi
echo " Log saved: ${LOG_FILE}"
echo "============================================================"

# Exit with non-zero if alerts were raised (useful for CI/monitoring)
exit "${ALERT}"
