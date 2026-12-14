import Foundation

/// Read-only resource sampling for the Franklin Ubuntu server. The output uses
/// the same optional-field model as MiniGoose so the existing status card and
/// trend charts can be reused without pretending Franklin has macOS volumes or
/// the MiniGoose health heartbeat.
public actor FranklinMonitor {
    private let runner: MiniGooseCommandRunning
    private var pollingTask: Task<Void, Never>?
    private var isFetching = false
    private var currentStatus = MiniGooseStatus.idle

    static let remoteScript = """
#!/bin/sh
set -u
now=$(date +%s)

cpu_counters() {
  awk '/^cpu / {print $2+$3+$4+$7+$8+$9, $5+$6; exit}' /proc/stat
}
cpu0=$(cpu_counters)
iface=$(ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
rx0=$(cat "/sys/class/net/$iface/statistics/rx_bytes" 2>/dev/null)
tx0=$(cat "/sys/class/net/$iface/statistics/tx_bytes" 2>/dev/null)
net_errors() {
  awk -v i="$iface" '
    $1==i ":" {
      # rx errs + rx drops + tx errs + tx drops
      print $4+$5+$12+$13
      exit
    }
  ' /proc/net/dev 2>/dev/null
}
errors0=$(net_errors)
if [ -n "$iface" ]; then
  errors=""
else
  errors0=""
fi
sleep 1
cpu1=$(cpu_counters)
rx1=$(cat "/sys/class/net/$iface/statistics/rx_bytes" 2>/dev/null)
tx1=$(cat "/sys/class/net/$iface/statistics/tx_bytes" 2>/dev/null)
errors1=$(net_errors)
if [ -n "$errors0" ] && [ -n "$errors1" ]; then
  errors=$((errors1-errors0))
fi
cpu_usage=$(awk -v a="$cpu0" -v b="$cpu1" 'BEGIN {split(a,x); split(b,y); busy=y[1]-x[1]; idle=y[2]-x[2]; total=busy+idle; if(total>0) printf "%.1f", busy*100/total}')
if [ -n "$rx0" ] && [ -n "$rx1" ] && [ -n "$tx0" ] && [ -n "$tx1" ]; then
  rx=$(( (rx1-rx0) ))
  tx=$(( (tx1-tx0) ))
else
  rx=""; tx=""
fi

mem=$(awk '
  /^MemTotal:/ {total=$2*1024}
  /^MemAvailable:/ {available=$2*1024}
  /^SwapTotal:/ {swap_total=$2*1024}
  /^SwapFree:/ {swap_free=$2*1024}
  END {print total, available, swap_total, swap_free}
' /proc/meminfo)
set -- $mem
mem_total=${1:-}; mem_available=${2:-}; swap_total=${3:-}; swap_free=${4:-}
mem_used=""
swap_used=""
if [ -n "$mem_total" ] && [ -n "$mem_available" ]; then mem_used=$((mem_total-mem_available)); fi
if [ -n "$swap_total" ] && [ -n "$swap_free" ]; then swap_used=$((swap_total-swap_free)); fi

disk=$(df -kP / 2>/dev/null | awk 'NR==2 {gsub("%", "", $5); print $5, $4*1024}')
set -- $disk
disk_used=${1:-}; disk_avail=${2:-}
ping_ms=$(ping -c 1 -W 1 223.5.5.5 2>/dev/null | awk -F'time=' '/time=/ {gsub(/ ms.*/, "", $2); print $2; exit}')
uptime=$(awk '{printf "%.0f", $1}' /proc/uptime 2>/dev/null)
load=$(cut -d" " -f1-3 /proc/loadavg 2>/dev/null)
cores=$(nproc 2>/dev/null)

printf '%s\n' 'FRANKLIN_V1'
printf '%s\n' "now=$now"
printf '%s\n' "cpu_usage=${cpu_usage:-}"
printf '%s\n' "load=$load"
printf '%s\n' "cores=${cores:-}"
printf '%s\n' "mem_total=${mem_total:-}"
printf '%s\n' "mem_used=${mem_used:-}"
printf '%s\n' "app_mem_used=${mem_used:-}"
printf '%s\n' "swap_used=${swap_used:-}"
printf '%s\n' "swap_total=${swap_total:-}"
printf '%s\n' "disk_used=${disk_used:-}"
printf '%s\n' "disk_avail=${disk_avail:-}"
printf '%s\n' "iface=${iface:-}"
printf '%s\n' "rx=${rx:-}"
printf '%s\n' "tx=${tx:-}"
printf '%s\n' "errors=${errors:-}"
printf '%s\n' "ping_ms=${ping_ms:-}"
printf '%s\n' "uptime=${uptime:-}"
"""

    public init(runner: MiniGooseCommandRunning = ProcessMiniGooseCommandRunner()) {
        self.runner = runner
    }

    public func startPolling(
        host: String,
        intervalSeconds: TimeInterval,
        onUpdate: @escaping @MainActor @Sendable (MiniGooseStatus) -> Void
    ) {
        stopPolling()
        let clamped = min(max(intervalSeconds, 10), 300)
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let before = await currentStatus
                await onUpdate(before.markingFetching())
                let updated = await refresh(host: host)
                await onUpdate(updated)
                try? await Task.sleep(for: .seconds(clamped))
            }
        }
    }

    public func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    public func refresh(host: String) async -> MiniGooseStatus {
        guard !isFetching else { return currentStatus }
        isFetching = true
        defer { isFetching = false }

        let started = Date()
        do {
            let output = try runner.run(host: host, script: Self.remoteScript)
            let metrics = try MiniGooseMetricsParser.parse(output)
            currentStatus = currentStatus.success(metrics)
        } catch let error as MiniGooseRunnerError {
            let message: String
            switch error {
            case .scriptEncodingFailed:
                message = "富兰克林采集脚本编码失败"
            case .timeout:
                message = "富兰克林 SSH 采集超时（90 秒）"
            case .executionFailed(let detail):
                message = "SSH 采集失败：\(detail)"
            }
            MiniGooseMonitor.FailureLog.write(
                host: host,
                started: started,
                message: message,
                file: "franklin-failures.log"
            )
            currentStatus = currentStatus.failure(message)
        } catch {
            let message = error.localizedDescription
            MiniGooseMonitor.FailureLog.write(
                host: host,
                started: started,
                message: message,
                file: "franklin-failures.log"
            )
            currentStatus = currentStatus.failure(message)
        }
        return currentStatus
    }
}
