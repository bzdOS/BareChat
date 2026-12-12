"""Close the guest's already-established TCP connections to one address.

The Windows Firewall Block rule stops new connections only; a connection that is
open (app A's sync long-poll) keeps flowing until it ends. This script deletes
the TCBs (SetTcpEntry, MIB_TCP_STATE_DELETE_TCB) of every IPv4 row whose remote
address is the stand, so the cut is in force at once. Rows to any other address
are not touched (guest agent / worker connections survive)."""
import re
import ipaddress


# CONTRACT: IPv4 literal -> PowerShell that closes every live connection to it (up to 5 rounds,
#   re-reading the table each time) and prints
#   tcp_closed=<n> tcp_failed=<m> tcp_live=<k> codes=<c1,c2|none> live=<state:port,...|none>
def tcp_close_script(address):
    ip = str(ipaddress.IPv4Address(address))
    return r"""$ErrorActionPreference = 'Stop'
Add-Type -Namespace Bc -Name TcpCut -MemberDefinition @'
[DllImport("iphlpapi.dll", SetLastError = true)]
static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool sort, int af, int cls, int reserved);
[DllImport("iphlpapi.dll")]
static extern int SetTcpEntry(IntPtr row);
// live = ESTABLISHED SYN_SENT SYN_RCVD FIN_WAIT1 FIN_WAIT2 CLOSE_WAIT CLOSING LAST_ACK
static bool Live(int s) { return s == 2 || s == 3 || s == 5 || s == 6 || s == 7 || s == 8 || s == 9 || s == 10; }
static System.Collections.Generic.List<int[]> Rows(uint want) {
    var list = new System.Collections.Generic.List<int[]>();
    int size = 0;
    GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 5, 0);
    IntPtr buf = System.Runtime.InteropServices.Marshal.AllocHGlobal(size + 4096);
    try {
        size += 4096;
        uint rc = GetExtendedTcpTable(buf, ref size, false, 2, 5, 0);
        if (rc != 0) throw new Exception("GetExtendedTcpTable rc=" + rc);
        int n = System.Runtime.InteropServices.Marshal.ReadInt32(buf);
        for (int i = 0; i < n; i++) {
            int off = 4 + i * 24;
            int state = System.Runtime.InteropServices.Marshal.ReadInt32(buf, off);
            uint remote = (uint)System.Runtime.InteropServices.Marshal.ReadInt32(buf, off + 12);
            if (remote != want || !Live(state)) continue;
            var r = new int[5];
            for (int k = 0; k < 5; k++) r[k] = System.Runtime.InteropServices.Marshal.ReadInt32(buf, off + k * 4);
            list.Add(r);
        }
    } finally { System.Runtime.InteropServices.Marshal.FreeHGlobal(buf); }
    return list;
}
static string Key(int[] r) { return r[1] + ":" + r[2] + ":" + r[4]; }
static int Port(int raw) { int p = raw & 0xFFFF; return ((p & 0xFF) << 8) | (p >> 8); }
public static string CloseTo(string ip) {
    uint want = BitConverter.ToUInt32(System.Net.IPAddress.Parse(ip).GetAddressBytes(), 0);
    int closed = 0;
    var codes = new System.Collections.Generic.SortedSet<int>();
    var errored = new System.Collections.Generic.HashSet<string>();
    IntPtr row = System.Runtime.InteropServices.Marshal.AllocHGlobal(20);
    System.Collections.Generic.List<int[]> live = null;
    try {
        for (int round = 0; round < 5; round++) {
            live = Rows(want);
            if (live.Count == 0) break;
            foreach (var r in live) {
                for (int k = 0; k < 5; k++) System.Runtime.InteropServices.Marshal.WriteInt32(row, k * 4, r[k]);
                System.Runtime.InteropServices.Marshal.WriteInt32(row, 0, 12);
                int e = SetTcpEntry(row);
                if (e == 0) closed++; else { codes.Add(e); errored.Add(Key(r)); }
            }
            System.Threading.Thread.Sleep(200);
            live = Rows(want);
            if (live.Count == 0) break;
        }
    } finally { System.Runtime.InteropServices.Marshal.FreeHGlobal(row); }
    int failed = 0;
    var left = new System.Collections.Generic.List<string>();
    foreach (var r in live) {
        if (errored.Contains(Key(r))) failed++;
        left.Add(r[0] + ":" + Port(r[2]));
    }
    return "tcp_closed=" + closed + " tcp_failed=" + failed + " tcp_live=" + live.Count
        + " codes=" + (codes.Count == 0 ? "none" : string.Join(",", codes))
        + " live=" + (left.Count == 0 ? "none" : string.Join(",", left));
}
'@
Write-Output ([Bc.TcpCut]::CloseTo('""" + ip + r"""'))
"""


# CONTRACT: PowerShell output -> dict(closed, failed, live, codes, rows) of the last
#   new-format line, or None when there is none. The old two-field line
#   "tcp_closed=N tcp_failed=M" (no tcp_live) is NOT understood: live is None, so the
#   caller treats it as a failure with a clear message (the current script never prints it).
def tcp_close_result(text):
    found = re.findall(r"tcp_closed=(\d+) tcp_failed=(\d+)(?: tcp_live=(\d+))?"
                       r"(?: codes=(\S+))?(?: live=(\S+))?", text or "")
    if not found:
        return None
    c, f, live, codes, rows = found[-1]
    return {"closed": int(c), "failed": int(f),
            "live": int(live) if live else None,
            "codes": codes or "", "rows": rows or ""}
