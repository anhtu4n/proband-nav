#!/usr/bin/env python3
"""
Generates 32-bit Truecolor RGBA PNG assets (PNG color_type = 6) for ProBandNav v2.0 on Xiaomi Vela OS.
Includes turn arrows, rider puck, traffic signal icon, speed/enforcement camera ("phạt nguội") icon,
and quick-settings icon.
"""
import math
import struct
import zlib
from pathlib import Path


def write_rgba_png(path: Path, width: int, height: int, pixels: bytearray) -> None:
    assert len(pixels) == width * height * 4

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    raw_rows = bytearray()
    stride = width * 4
    for y in range(height):
        raw_rows.append(0)
        raw_rows.extend(pixels[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw_rows), 9))
        + chunk(b"IEND", b"")
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(png)


class Canvas:
    def __init__(self, w: int, h: int):
        self.w = w
        self.h = h
        self.buf = bytearray(w * h * 4)

    def blend(self, x: int, y: int, r: int, g: int, b: int, a: float) -> None:
        if x < 0 or y < 0 or x >= self.w or y >= self.h or a <= 0.0:
            return
        a = min(1.0, a)
        idx = (y * self.w + x) * 4
        dst_a = self.buf[idx + 3] / 255.0
        out_a = a + dst_a * (1.0 - a)
        if out_a <= 1e-6:
            return
        self.buf[idx] = int((r * a + self.buf[idx] * dst_a * (1.0 - a)) / out_a)
        self.buf[idx + 1] = int((g * a + self.buf[idx + 1] * dst_a * (1.0 - a)) / out_a)
        self.buf[idx + 2] = int((b * a + self.buf[idx + 2] * dst_a * (1.0 - a)) / out_a)
        self.buf[idx + 3] = int(out_a * 255)

    def fill_circle(self, cx: float, cy: float, radius: float, color: tuple[int, int, int, float]) -> None:
        r, g, b, alpha = color
        x0 = max(0, int(cx - radius - 2))
        x1 = min(self.w - 1, int(cx + radius + 2))
        y0 = max(0, int(cy - radius - 2))
        y1 = min(self.h - 1, int(cy + radius + 2))
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                d = math.hypot(x - cx, y - cy)
                cov = max(0.0, min(1.0, radius + 0.5 - d))
                if cov > 0:
                    self.blend(x, y, r, g, b, alpha * cov)

    def fill_round_rect(
        self, x0: int, y0: int, x1: int, y1: int, rad: int, color: tuple[int, int, int, float]
    ) -> None:
        r, g, b, alpha = color
        for y in range(max(0, y0), min(self.h, y1 + 1)):
            for x in range(max(0, x0), min(self.w, x1 + 1)):
                cx = min(max(x, x0 + rad), x1 - rad)
                cy = min(max(y, y0 + rad), y1 - rad)
                d = math.hypot(x - cx, y - cy)
                if d <= rad + 0.5:
                    cov = max(0.0, min(1.0, rad + 0.5 - d)) if d > rad - 0.5 else 1.0
                    self.blend(x, y, r, g, b, alpha * cov)

    def stroke_segment(
        self,
        x1: float,
        y1: float,
        x2: float,
        y2: float,
        thickness: float,
        color: tuple[int, int, int, float],
    ) -> None:
        r, g, b, alpha = color
        half = thickness / 2.0
        xmin = max(0, int(min(x1, x2) - half - 2))
        xmax = min(self.w - 1, int(max(x1, x2) + half + 2))
        ymin = max(0, int(min(y1, y2) - half - 2))
        ymax = min(self.h - 1, int(max(y1, y2) + half + 2))
        dx = x2 - x1
        dy = y2 - y1
        len_sq = dx * dx + dy * dy
        for y in range(ymin, ymax + 1):
            for x in range(xmin, xmax + 1):
                if len_sq < 1e-6:
                    d = math.hypot(x - x1, y - y1)
                else:
                    t = max(0.0, min(1.0, ((x - x1) * dx + (y - y1) * dy) / len_sq))
                    d = math.hypot(x - (x1 + t * dx), y - (y1 + t * dy))
                cov = max(0.0, min(1.0, half + 0.6 - d))
                if cov > 0:
                    self.blend(x, y, r, g, b, alpha * cov)

    def fill_triangle(
        self,
        p1: tuple[float, float],
        p2: tuple[float, float],
        p3: tuple[float, float],
        color: tuple[int, int, int, float],
    ) -> None:
        r, g, b, alpha = color
        xmin = max(0, int(min(p1[0], p2[0], p3[0]) - 1))
        xmax = min(self.w - 1, int(max(p1[0], p2[0], p3[0]) + 1))
        ymin = max(0, int(min(p1[1], p2[1], p3[1]) - 1))
        ymax = min(self.h - 1, int(max(p1[1], p2[1], p3[1]) + 1))

        def edge(a, b_, c):
            return (c[0] - a[0]) * (b_[1] - a[1]) - (c[1] - a[1]) * (b_[0] - a[0])

        area = edge(p1, p2, p3)
        if abs(area) < 1e-6:
            return
        for y in range(ymin, ymax + 1):
            for x in range(xmin, xmax + 1):
                inside = 0
                for sx in (0.25, 0.75):
                    for sy in (0.25, 0.75):
                        pt = (x + sx, y + sy)
                        w0 = edge(p2, p3, pt)
                        w1 = edge(p3, p1, pt)
                        w2 = edge(p1, p2, pt)
                        if (area > 0 and w0 >= 0 and w1 >= 0 and w2 >= 0) or (
                            area < 0 and w0 <= 0 and w1 <= 0 and w2 <= 0
                        ):
                            inside += 1
                if inside:
                    self.blend(x, y, r, g, b, alpha * (inside / 4.0))


def build_logo(out_dir: Path) -> None:
    c = Canvas(192, 192)
    c.fill_circle(96, 96, 88, (8, 20, 36, 1.0))
    c.fill_circle(96, 96, 80, (12, 30, 52, 1.0))
    c.stroke_segment(46, 144, 86, 98, 18, (0, 229, 255, 0.25))
    c.stroke_segment(86, 98, 134, 58, 18, (0, 229, 255, 0.25))
    c.stroke_segment(46, 144, 86, 98, 10, (0, 229, 255, 1.0))
    c.stroke_segment(86, 98, 134, 58, 10, (16, 245, 160, 1.0))
    c.fill_triangle((148, 44), (114, 50), (140, 78), (16, 245, 160, 1.0))
    c.fill_circle(46, 144, 9, (255, 255, 255, 1.0))
    write_rgba_png(out_dir / "logo.png", 192, 192, c.buf)


def build_rider_puck(icons_dir: Path) -> None:
    c = Canvas(56, 56)
    c.fill_circle(28, 28, 25, (0, 229, 255, 0.22))
    c.fill_circle(28, 28, 18, (6, 14, 24, 0.94))
    c.fill_triangle((28, 8), (14, 41), (28, 34), (255, 255, 255, 1.0))
    c.fill_triangle((28, 8), (28, 34), (42, 41), (0, 229, 255, 1.0))
    write_rgba_png(icons_dir / "rider_puck.png", 56, 56, c.buf)


def build_safety_icons(icons_dir: Path) -> None:
    # 1. Speed / Red-light Enforcement Camera ("Phạt nguội") 36x36
    c = Canvas(36, 36)
    c.fill_round_rect(4, 9, 25, 26, 5, (255, 184, 48, 1.0))
    c.fill_triangle((25, 14), (33, 10), (33, 25), (255, 184, 48, 1.0))
    c.fill_circle(14, 17, 5.5, (20, 24, 34, 1.0))
    c.fill_circle(14, 17, 2.5, (255, 59, 92, 1.0))
    write_rgba_png(icons_dir / "speed_camera.png", 36, 36, c.buf)

    # 2. Traffic Signal ("Đèn giao thông") 36x36
    c = Canvas(36, 36)
    c.fill_round_rect(10, 3, 26, 33, 6, (30, 42, 62, 1.0))
    c.fill_circle(18, 9, 3.8, (255, 59, 92, 1.0))
    c.fill_circle(18, 18, 3.8, (255, 184, 48, 1.0))
    c.fill_circle(18, 27, 3.8, (16, 245, 160, 1.0))
    write_rgba_png(icons_dir / "traffic_light.png", 36, 36, c.buf)

    # 3. Settings / Eco Control icon 36x36
    c = Canvas(36, 36)
    c.fill_circle(18, 18, 12, (140, 168, 204, 1.0))
    for k in range(8):
        ang = k * math.pi / 4.0
        c.fill_circle(18 + math.cos(ang) * 13, 18 + math.sin(ang) * 13, 3.2, (140, 168, 204, 1.0))
    c.fill_circle(18, 18, 6, (10, 18, 30, 1.0))
    write_rgba_png(icons_dir / "settings_gear.png", 36, 36, c.buf)


def build_turn_icons(icons_dir: Path) -> None:
    white = (255, 255, 255, 1.0)
    cyan = (0, 229, 255, 1.0)
    green = (34, 242, 154, 1.0)
    amber = (255, 188, 46, 1.0)

    c = Canvas(64, 64)
    c.stroke_segment(32, 54, 32, 20, 8, white)
    c.fill_triangle((32, 8), (17, 26), (47, 26), green)
    write_rgba_png(icons_dir / "turn_straight.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.stroke_segment(22, 54, 22, 26, 8, white)
    c.stroke_segment(22, 26, 44, 26, 8, white)
    c.fill_triangle((56, 26), (38, 12), (38, 40), cyan)
    write_rgba_png(icons_dir / "turn_right.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.stroke_segment(42, 54, 42, 26, 8, white)
    c.stroke_segment(42, 26, 20, 26, 8, white)
    c.fill_triangle((8, 26), (26, 12), (26, 40), cyan)
    write_rgba_png(icons_dir / "turn_left.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.stroke_segment(24, 54, 24, 34, 8, white)
    c.stroke_segment(24, 34, 43, 17, 8, white)
    c.fill_triangle((53, 9), (32, 12), (48, 30), cyan)
    write_rgba_png(icons_dir / "turn_slight_right.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.stroke_segment(40, 54, 40, 34, 8, white)
    c.stroke_segment(40, 34, 21, 17, 8, white)
    c.fill_triangle((11, 9), (16, 30), (32, 12), cyan)
    write_rgba_png(icons_dir / "turn_slight_left.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.stroke_segment(42, 54, 42, 22, 8, white)
    c.stroke_segment(42, 22, 22, 22, 8, white)
    c.stroke_segment(22, 22, 22, 40, 8, white)
    c.fill_triangle((22, 54), (9, 36), (35, 36), amber)
    write_rgba_png(icons_dir / "turn_uturn.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.fill_circle(32, 32, 16, cyan)
    c.fill_circle(32, 32, 9, (12, 18, 28, 1.0))
    c.stroke_segment(32, 56, 32, 46, 7, white)
    c.fill_triangle((54, 18), (38, 14), (46, 30), green)
    write_rgba_png(icons_dir / "turn_roundabout.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.fill_circle(32, 24, 16, green)
    c.fill_circle(32, 24, 6, (10, 20, 30, 1.0))
    c.fill_triangle((32, 56), (18, 31), (46, 31), green)
    write_rgba_png(icons_dir / "turn_arrive.png", 64, 64, c.buf)

    c = Canvas(64, 64)
    c.fill_circle(32, 32, 26, (20, 44, 76, 1.0))
    c.stroke_segment(32, 14, 32, 50, 5, cyan)
    c.stroke_segment(32, 14, 44, 24, 4.5, cyan)
    c.stroke_segment(44, 24, 20, 42, 4.5, cyan)
    c.stroke_segment(32, 50, 44, 40, 4.5, cyan)
    c.stroke_segment(44, 40, 20, 22, 4.5, cyan)
    write_rgba_png(icons_dir / "ble_wait.png", 64, 64, c.buf)


if __name__ == "__main__":
    # Use path v2icons/ so Vela image path cache never serves stale v1 assets across updates
    common = Path("/home/antigravity/proband-nav/band-app/src/common")
    build_logo(common)
    icons_v2 = common / "v2icons"
    build_rider_puck(icons_v2)
    build_turn_icons(icons_v2)
    build_safety_icons(icons_v2)
    print("Generated v2.0 Truecolor RGBA icons successfully.")
