import re, sys, struct
# usage: scripts/t6040-atc-tunables-diff.py <adt-dump>.adt.txt <aurora>/arch/arm64/boot/dts/apple/t6040-j616s-usb3.dtsi
# Offline and read-only. The first argument is a text dump of the machine's Apple Device Tree.
# Decodes every atc-phyN tunable table in our ADT dump and diffs it against Aurora's J616s DT values (2026-11-02).
adt, dtsi = sys.argv[1], sys.argv[2]
# ADT -> per node dict of tunable props (hex strings)
nodes = {}; cur = None
for line in open(adt, errors='replace'):
    m = re.match(r'^ {8}((atc-phy\d|usb-drd\d)) \{', line)
    if m: cur = m.group(1); nodes[cur] = {}; continue
    if re.match(r'^ {8}\S', line): cur = None
    if cur:
        m = re.match(r'^ {12}(tunable_\w+) = ([0-9a-f]+)\s*$', line)
        if m: nodes[cur][m.group(1)] = m.group(2)
def dec(h):
    b = bytes.fromhex(h); out = []
    for i in range(0, len(b), 12):
        o, mk, v = struct.unpack('<III', b[i:i+12]); out.append((o & 0x7ffffff, o >> 27, mk, v))
    return out
MAP = {  # aurora prop -> (adt prop, delta)
 'apple,tunable-axi2af': ('tunable_ATC0AXI2AF', 0), 'apple,tunable-fabric': ('tunable_ATC_FABRIC', 0),
 'apple,tunable-common-cfg': ('tunable_ATC_COMMON_CFG', 0), 'apple,tunable-axi2af-lioa': ('tunable_ATC0AXI2AF_LIOA', 0),
 'apple,tunable-lane0': ('tunable_LN0_RX_CFG_TX_OF_RXCLK', 0xd000), 'apple,tunable-lane1': ('tunable_LN1_RX_CFG_TX_OF_RXCLK', 0x1d000),
 'apple,tunable-aus40cmn-shm': ('tunable_AUS40CMN_SHM', 0xa00), 'apple,tunable-auspll': ('tunable_AUSPLL_CORE', 0x3200),
 'apple,tunable-cio4pll': ('tunable_CIO4PLL_CORE', 0x3a00), 'apple,tunable-usb2-host': ('tunable_USB2PHY_HOST', 0),
}
# Aurora dtsi blocks
txt = open(dtsi).read()
blocks = dict(re.findall(r'&(atcphy\d|usb_drd\d) \{(.*?)\n\};', txt, re.S))
flags = set()
for n in range(3):
    a = blocks['atcphy%d' % n]
    props = dict((p, v) for p, v in re.findall(r'(apple,tunable-[\w-]+) =(.*?);', a, re.S))
    for p, raw in props.items():
        nums = [int(x, 16) for x in re.findall(r'0x[0-9a-f]+', re.sub(r'/\*.*?\*/', '', raw))]
        au = [tuple(nums[i:i+3]) for i in range(0, len(nums), 3)]
        if p == 'apple,tunable-pipehandler':
            ad = dec(nodes['usb-drd%d' % n]['tunable_PIPE_HANDLER_DEFAULT']); delta = 0
        else:
            ap, delta = MAP[p]; ad = dec(nodes['atc-phy%d' % n][ap])
        for e in ad: flags.add(e[1])
        adl = [(o + delta, mk, v) for o, f, mk, v in ad]
        if len(adl) != len(au): print('ATC%d %s COUNT j616s=%d j614s=%d' % (n, p, len(au), len(adl)))
        for i, (x, y) in enumerate(zip(au, adl)):
            if x != y: print('ATC%d %s entry %d: J616s <%#x %#010x %#010x>  J614s <%#x %#010x %#010x>' % ((n, p, i) + x + y))
print('ADT offset high-bit flags seen:', sorted(flags))
# also print J614s tables for atc-phy3 vs atc-phy0
for p, (ap, d) in MAP.items():
    a0 = nodes['atc-phy0'].get(ap); a3 = nodes.get('atc-phy3', {}).get(ap)
    if a0 != a3: print('atc-phy3 differs from atc-phy0 in', ap)
# usb-drd tables identical across ports?
for k in nodes['usb-drd0']:
    vals = [nodes.get('usb-drd%d' % n, {}).get(k) for n in range(3)]
    if len(set(vals)) > 1: print('usb-drd differ', k)
for k, v in nodes['usb-drd0'].items(): print('usb-drd0', k, [tuple(hex(z) for z in (o, mk, val)) for o, f, mk, val in dec(v)])
