import sys, glob, numpy as np
from PIL import Image
for d in sys.argv[1:]:
    fs = sorted(glob.glob(d + '/*.png')); counts = []
    for f in fs:
        a = np.asarray(Image.open(f).convert('RGB')).astype(int)
        mag = (abs(a[...,0]-255) < 40) & (a[...,1] < 40) & (abs(a[...,2]-255) < 40)
        counts.append(int((~mag).sum()))
    c = np.array(counts); med = np.median(c)
    low = [(fs[i].split('/')[-1], counts[i]) for i in range(len(c)) if c[i] < 0.3*med]
    print(d, 'frames', len(c), 'median snoopy px', int(med), 'min', c.min(), 'frames<30%median:', len(low), low[:5])
