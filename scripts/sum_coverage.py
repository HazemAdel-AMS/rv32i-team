import glob, re, collections
hits = collections.Counter()
for f in glob.glob('cov/*.dat'):
    for line in open(f, errors='replace'):
        m = re.match(r"C '(.*)' (\d+)$", line.rstrip('\n'))
        if not m: continue
        name = re.search(r'\b(c_\w+)', m.group(1).split('\x01h\x02')[-1])
        if name: hits[name.group(1)] += int(m.group(2))
for n, v in sorted(hits.items()):
    print(f'{n:14s} {v}')
print(f'Covered: {sum(v > 0 for v in hits.values())}/{len(hits)}')
