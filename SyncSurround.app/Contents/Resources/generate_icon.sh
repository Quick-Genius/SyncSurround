#!/bin/bash
# Generate app icon from SVG using sips (built into macOS)
# Run this script to create the AppIcon.icns file

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ICONSET_DIR="$SCRIPT_DIR/AppIcon.iconset"

mkdir -p "$ICONSET_DIR"

# Create a simple app icon using Python (available on macOS)
python3 << 'PYEOF'
import struct, zlib, os

def create_png(width, height, filename):
    """Create a simple gradient icon with speaker symbol."""
    pixels = []
    for y in range(height):
        row = []
        for x in range(width):
            # Gradient background: deep blue to lighter blue
            t = y / height
            r = int(27 + t * 20)
            g = int(58 + t * 60)
            b = int(92 + t * 80)

            # Draw concentric circles (speaker waves)
            cx, cy = width // 2, height // 2
            dx, dy = x - cx, y - cy
            dist = (dx*dx + dy*dy) ** 0.5
            radius = min(width, height) * 0.35

            # Speaker body (left side rectangle)
            if abs(dx) < radius * 0.25 and abs(dy) < radius * 0.4:
                r, g, b = 255, 255, 255

            # Speaker cone (triangle on right)
            if dx > 0 and dx < radius * 0.5 and abs(dy) < dx * 0.8:
                r, g, b = 255, 255, 255

            # Sound waves (arcs on right side)
            if dx > radius * 0.3:
                for wave_r in [radius * 0.6, radius * 0.8, radius]:
                    wave_dist = abs(dist - wave_r)
                    if wave_dist < radius * 0.04 and dx > 0:
                        alpha = max(0, 1.0 - abs(dy) / (wave_r * 0.8))
                        if alpha > 0.3:
                            r = min(255, int(r * (1-alpha) + 255 * alpha))
                            g = min(255, int(g * (1-alpha) + 255 * alpha))
                            b = min(255, int(b * (1-alpha) + 255 * alpha))

            # Rounded corners
            corner_r = width * 0.18
            for cx2, cy2 in [(corner_r, corner_r), (width-corner_r, corner_r),
                             (corner_r, height-corner_r), (width-corner_r, height-corner_r)]:
                if ((x < corner_r or x > width-corner_r) and
                    (y < corner_r or y > height-corner_r)):
                    d = ((x-cx2)**2 + (y-cy2)**2)**0.5
                    if d > corner_r:
                        r, g, b = 0, 0, 0
                        # Actually make transparent by setting alpha
                        row.append((0, 0, 0, 0))
                        continue

            row.append((r, g, b, 255))
        pixels.append(row)

    # Encode as PNG
    def make_png(w, h, pixels):
        def write_chunk(chunk_type, data):
            chunk = chunk_type + data
            return struct.pack('>I', len(data)) + chunk + struct.pack('>I', zlib.crc32(chunk) & 0xFFFFFFFF)

        header = b'\x89PNG\r\n\x1a\n'
        ihdr = write_chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))

        raw = b''
        for row in pixels:
            raw += b'\x00'  # filter byte
            for r, g, b, a in row:
                raw += struct.pack('BBBB', r, g, b, a)

        idat = write_chunk(b'IDAT', zlib.compress(raw, 9))
        iend = write_chunk(b'IEND', b'')

        return header + ihdr + idat + iend

    png_data = make_png(width, height, pixels)
    with open(filename, 'wb') as f:
        f.write(png_data)

script_dir = os.path.dirname(os.path.abspath(__file__)) if '__file__' in dir() else '.'
iconset = os.path.join(script_dir, 'AppIcon.iconset')
os.makedirs(iconset, exist_ok=True)

sizes = [16, 32, 64, 128, 256, 512, 1024]
for size in sizes:
    create_png(size, size, os.path.join(iconset, f'icon_{size}x{size}.png'))
    if size <= 512:
        create_png(size*2, size*2, os.path.join(iconset, f'icon_{size}x{size}@2x.png'))

print("Icon PNGs generated in AppIcon.iconset/")
print("Run: iconutil -c icns AppIcon.iconset -o AppIcon.icns")
PYEOF

# Convert iconset to icns (macOS only)
if command -v iconutil &>/dev/null; then
    iconutil -c icns "$ICONSET_DIR" -o "$SCRIPT_DIR/AppIcon.icns"
    echo "AppIcon.icns created successfully"
    rm -rf "$ICONSET_DIR"
else
    echo "iconutil not found (not on macOS). Icon PNGs are in AppIcon.iconset/"
fi
