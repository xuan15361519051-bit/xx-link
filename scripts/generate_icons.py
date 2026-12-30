#!/usr/bin/env python3
"""Generate canonical XX Link icon assets for Windows, Android, macOS, Linux, and Flutter."""

from __future__ import annotations

import io
import math
import struct
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent

# Canonical XX Link SVG from flutter/assets/icon.svg
CANONICAL_ICON_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">
  <defs>
    <linearGradient id="xxBg" x1="0.15" y1="0" x2="0.85" y2="1">
      <stop offset="0%" stop-color="#0E1525"/>
      <stop offset="100%" stop-color="#172542"/>
    </linearGradient>
    <radialGradient id="xxCenterGlow" cx="0.5" cy="0.5" r="0.46">
      <stop offset="0%" stop-color="#38BDF8" stop-opacity="0.10"/>
      <stop offset="100%" stop-color="#38BDF8" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="xxTopSheen" cx="0.5" cy="0.06" r="0.52">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.11"/>
      <stop offset="100%" stop-color="#FFFFFF" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="xxLinkFacet" x1="0.2" y1="0" x2="0.8" y2="1">
      <stop offset="0%" stop-color="#38BDF8"/>
      <stop offset="100%" stop-color="#3B82F6"/>
    </linearGradient>
    <clipPath id="xxSquircleClip">
      <path d="M496.00,256.00L495.87,320.71L495.50,343.43L494.87,360.19L493.98,373.93L492.85,385.74L491.45,396.17L489.80,405.54L487.88,414.07L485.70,421.87L483.24,429.06L480.51,435.71L477.49,441.88L474.19,447.60L470.58,452.92L466.67,457.85L462.43,462.43L457.85,466.67L452.92,470.58L447.60,474.19L441.88,477.49L435.71,480.51L429.06,483.24L421.87,485.70L414.07,487.88L405.54,489.80L396.17,491.45L385.74,492.85L373.93,493.98L360.19,494.87L343.43,495.50L320.71,495.87L256.00,496.00L191.29,495.87L168.57,495.50L151.81,494.87L138.07,493.98L126.26,492.85L115.83,491.45L106.46,489.80L97.93,487.88L90.13,485.70L82.94,483.24L76.29,480.51L70.12,477.49L64.40,474.19L59.08,470.58L54.15,466.67L49.57,462.43L45.33,457.85L41.42,452.92L37.81,447.60L34.51,441.88L31.49,435.71L28.76,429.06L26.30,421.87L24.12,414.07L22.20,405.54L20.55,396.17L19.15,385.74L18.02,373.93L17.13,360.19L16.50,343.43L16.13,320.71L16.00,256.00L16.13,191.29L16.50,168.57L17.13,151.81L18.02,138.07L19.15,126.26L20.55,115.83L22.20,106.46L24.12,97.93L26.30,90.13L28.76,82.94L31.49,76.29L34.51,70.12L37.81,64.40L41.42,59.08L45.33,54.15L49.57,49.57L54.15,45.33L59.08,41.42L64.40,37.81L70.12,34.51L76.29,31.49L82.94,28.76L90.13,26.30L97.93,24.12L106.46,22.20L115.83,20.55L126.26,19.15L138.07,18.02L151.81,17.13L168.57,16.50L191.29,16.13L256.00,16.00L320.71,16.13L343.43,16.50L360.19,17.13L373.93,18.02L385.74,19.15L396.17,20.55L405.54,22.20L414.07,24.12L421.87,26.30L429.06,28.76L435.71,31.49L441.88,34.51L447.60,37.81L452.92,41.42L457.85,45.33L462.43,49.57L466.67,54.15L470.58,59.08L474.19,64.40L477.49,70.12L480.51,76.29L483.24,82.94L485.70,90.13L487.88,97.93L489.80,106.46L491.45,115.83L492.85,126.26L493.98,138.07L494.87,151.81L495.50,168.57L495.87,191.29Z"/>
    </clipPath>
  </defs>
  <g clip-path="url(#xxSquircleClip)">
    <path d="M496.00,256.00L495.87,320.71L495.50,343.43L494.87,360.19L493.98,373.93L492.85,385.74L491.45,396.17L489.80,405.54L487.88,414.07L485.70,421.87L483.24,429.06L480.51,435.71L477.49,441.88L474.19,447.60L470.58,452.92L466.67,457.85L462.43,462.43L457.85,466.67L452.92,470.58L447.60,474.19L441.88,477.49L435.71,480.51L429.06,483.24L421.87,485.70L414.07,487.88L405.54,489.80L396.17,491.45L385.74,492.85L373.93,493.98L360.19,494.87L343.43,495.50L320.71,495.87L256.00,496.00L191.29,495.87L168.57,495.50L151.81,494.87L138.07,493.98L126.26,492.85L115.83,491.45L106.46,489.80L97.93,487.88L90.13,485.70L82.94,483.24L76.29,480.51L70.12,477.49L64.40,474.19L59.08,470.58L54.15,466.67L49.57,462.43L45.33,457.85L41.42,452.92L37.81,447.60L34.51,441.88L31.49,435.71L28.76,429.06L26.30,421.87L24.12,414.07L22.20,405.54L20.55,396.17L19.15,385.74L18.02,373.93L17.13,360.19L16.50,343.43L16.13,320.71L16.00,256.00L16.13,191.29L16.50,168.57L17.13,151.81L18.02,138.07L19.15,126.26L20.55,115.83L22.20,106.46L24.12,97.93L26.30,90.13L28.76,82.94L31.49,76.29L34.51,70.12L37.81,64.40L41.42,59.08L45.33,54.15L49.57,49.57L54.15,45.33L59.08,41.42L64.40,37.81L70.12,34.51L76.29,31.49L82.94,28.76L90.13,26.30L97.93,24.12L106.46,22.20L115.83,20.55L126.26,19.15L138.07,18.02L151.81,17.13L168.57,16.50L191.29,16.13L256.00,16.00L320.71,16.13L343.43,16.50L360.19,17.13L373.93,18.02L385.74,19.15L396.17,20.55L405.54,22.20L414.07,24.12L421.87,26.30L429.06,28.76L435.71,31.49L441.88,34.51L447.60,37.81L452.92,41.42L457.85,45.33L462.43,49.57L466.67,54.15L470.58,59.08L474.19,64.40L477.49,70.12L480.51,76.29L483.24,82.94L485.70,90.13L487.88,97.93L489.80,106.46L491.45,115.83L492.85,126.26L493.98,138.07L494.87,151.81L495.50,168.57L495.87,191.29Z" fill="url(#xxBg)"/>
    <rect x="0" y="0" width="512" height="512" fill="url(#xxCenterGlow)"/>
    <ellipse cx="256" cy="96" rx="220" ry="128" fill="url(#xxTopSheen)"/>
  </g>
  <path d="M495.00,256.00L494.87,320.44L494.50,343.06L493.87,359.76L492.99,373.44L491.86,385.20L490.47,395.59L488.82,404.92L486.91,413.41L484.74,421.18L482.29,428.34L479.57,434.96L476.57,441.10L473.28,446.80L469.69,452.10L465.79,457.01L461.57,461.57L457.01,465.79L452.10,469.69L446.80,473.28L441.10,476.57L434.96,479.57L428.34,482.29L421.18,484.74L413.41,486.91L404.92,488.82L395.59,490.47L385.20,491.86L373.44,492.99L359.76,493.87L343.06,494.50L320.44,494.87L256.00,495.00L191.56,494.87L168.94,494.50L152.24,493.87L138.56,492.99L126.80,491.86L116.41,490.47L107.08,488.82L98.59,486.91L90.82,484.74L83.66,482.29L77.04,479.57L70.90,476.57L65.20,473.28L59.90,469.69L54.99,465.79L50.43,461.57L46.21,457.01L42.31,452.10L38.72,446.80L35.43,441.10L32.43,434.96L29.71,428.34L27.26,421.18L25.09,413.41L23.18,404.92L21.53,395.59L20.14,385.20L19.01,373.44L18.13,359.76L17.50,343.06L17.13,320.44L17.00,256.00L17.13,191.56L17.50,168.94L18.13,152.24L19.01,138.56L20.14,126.80L21.53,116.41L23.18,107.08L25.09,98.59L27.26,90.82L29.71,83.66L32.43,77.04L35.43,70.90L38.72,65.20L42.31,59.90L46.21,54.99L50.43,50.43L54.99,46.21L59.90,42.31L65.20,38.72L70.90,35.43L77.04,32.43L83.66,29.71L90.82,27.26L98.59,25.09L107.08,23.18L116.41,21.53L126.80,20.14L138.56,19.01L152.24,18.13L168.94,17.50L191.56,17.13L256.00,17.00L320.44,17.13L343.06,17.50L359.76,18.13L373.44,19.01L385.20,20.14L395.59,21.53L404.92,23.18L413.41,25.09L421.18,27.26L428.34,29.71L434.96,32.43L441.10,35.43L446.80,38.72L452.10,42.31L457.01,46.21L461.57,50.43L465.79,54.99L469.69,59.90L473.28,65.20L476.57,70.90L479.57,77.04L482.29,83.66L484.74,90.82L486.91,98.59L488.82,107.08L490.47,116.41L491.86,126.80L492.99,138.56L493.87,152.24L494.50,168.94L494.87,191.56Z" fill="none" stroke="rgba(255,255,255,0.16)" stroke-width="2"/>
  <g>
    <path d="M319.96,235.00 Q324.46,235.00 322.23,238.91 L302.80,273.09 Q300.57,277.00 296.07,277.00 L215.93,277.00 Q211.43,277.00 209.20,273.09 L189.77,238.91 Q187.54,235.00 192.04,235.00 Z" fill="url(#xxLinkFacet)"/>
    <path d="M128.93,358.00 Q133.43,358.00 135.66,354.09 L162.75,306.44 Q164.97,302.53 162.75,298.62 L144.77,266.99 Q142.54,263.08 140.32,266.99 L90.79,354.09 Q88.57,358.00 93.07,358.00 Z" fill="#FFFFFF"/>
    <path d="M202.85,228.00 Q207.35,228.00 209.58,224.09 L247.21,157.91 Q249.43,154.00 244.93,154.00 L209.07,154.00 Q204.57,154.00 202.34,157.91 L175.25,205.56 Q173.03,209.47 175.25,213.38 L181.34,224.09 Q183.56,228.00 188.06,228.00 Z" fill="#FFFFFF"/>
    <path d="M367.23,266.99 Q369.46,263.08 371.68,266.99 L421.21,354.09 Q423.43,358.00 418.93,358.00 L383.07,358.00 Q378.57,358.00 376.34,354.09 L349.25,306.44 Q347.03,302.53 349.25,298.62 Z" fill="#FFFFFF"/>
    <path d="M336.75,205.56 Q338.97,209.47 336.75,213.38 L330.66,224.09 Q328.44,228.00 323.94,228.00 L309.15,228.00 Q304.65,228.00 302.42,224.09 L264.79,157.91 Q262.57,154.00 267.07,154.00 L302.93,154.00 Q307.43,154.00 309.66,157.91 Z" fill="#FFFFFF"/>
    <path d="M90.79,157.91 Q88.57,154.00 93.07,154.00 L128.93,154.00 Q133.43,154.00 135.66,157.91 L247.21,354.09 Q249.43,358.00 244.93,358.00 L209.07,358.00 Q204.57,358.00 202.34,354.09 Z" fill="#FFFFFF"/>
    <path d="M264.79,354.09 Q262.57,358.00 267.07,358.00 L302.93,358.00 Q307.43,358.00 309.66,354.09 L421.21,157.91 Q423.43,154.00 418.93,154.00 L383.07,154.00 Q378.57,154.00 376.34,157.91 Z" fill="#FFFFFF"/>
  </g>
</svg>
"""

HEADER_LOGO_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 160" width="640" height="160">
  <defs>
    <linearGradient id="xxHdrBg" x1="0.15" y1="0" x2="0.85" y2="1">
      <stop offset="0%" stop-color="#0E1525"/>
      <stop offset="100%" stop-color="#172542"/>
    </linearGradient>
    <linearGradient id="xxHdrFacet" x1="0.2" y1="0" x2="0.8" y2="1">
      <stop offset="0%" stop-color="#38BDF8"/>
      <stop offset="100%" stop-color="#3B82F6"/>
    </linearGradient>
  </defs>
  <g transform="translate(24, 16) scale(0.25)">
    <rect x="16" y="16" width="480" height="480" rx="112" ry="112" fill="url(#xxHdrBg)" stroke="rgba(255,255,255,0.16)" stroke-width="4"/>
    <path d="M319.96,235.00 Q324.46,235.00 322.23,238.91 L302.80,273.09 Q300.57,277.00 296.07,277.00 L215.93,277.00 Q211.43,277.00 209.20,273.09 L189.77,238.91 Q187.54,235.00 192.04,235.00 Z" fill="url(#xxHdrFacet)"/>
    <path d="M128.93,358.00 Q133.43,358.00 135.66,354.09 L162.75,306.44 Q164.97,302.53 162.75,298.62 L144.77,266.99 Q142.54,263.08 140.32,266.99 L90.79,354.09 Q88.57,358.00 93.07,358.00 Z" fill="#FFFFFF"/>
    <path d="M202.85,228.00 Q207.35,228.00 209.58,224.09 L247.21,157.91 Q249.43,154.00 244.93,154.00 L209.07,154.00 Q204.57,154.00 202.34,157.91 L175.25,205.56 Q173.03,209.47 175.25,213.38 L181.34,224.09 Q183.56,228.00 188.06,228.00 Z" fill="#FFFFFF"/>
    <path d="M367.23,266.99 Q369.46,263.08 371.68,266.99 L421.21,354.09 Q423.43,358.00 418.93,358.00 L383.07,358.00 Q378.57,358.00 376.34,354.09 L349.25,306.44 Q347.03,302.53 349.25,298.62 Z" fill="#FFFFFF"/>
    <path d="M336.75,205.56 Q338.97,209.47 336.75,213.38 L330.66,224.09 Q328.44,228.00 323.94,228.00 L309.15,228.00 Q304.65,228.00 302.42,224.09 L264.79,157.91 Q262.57,154.00 267.07,154.00 L302.93,154.00 Q307.43,154.00 309.66,157.91 Z" fill="#FFFFFF"/>
    <path d="M90.79,157.91 Q88.57,154.00 93.07,154.00 L128.93,154.00 Q133.43,154.00 135.66,157.91 L247.21,354.09 Q249.43,358.00 244.93,358.00 L209.07,358.00 Q204.57,358.00 202.34,354.09 Z" fill="#FFFFFF"/>
    <path d="M264.79,354.09 Q262.57,358.00 267.07,358.00 L302.93,358.00 Q307.43,358.00 309.66,354.09 L421.21,157.91 Q423.43,154.00 418.93,154.00 L383.07,154.00 Q378.57,154.00 376.34,157.91 Z" fill="#FFFFFF"/>
  </g>
  <text x="176" y="102" font-family="Segoe UI, Inter, Helvetica Neue, Arial, sans-serif" font-size="68" font-weight="700" letter-spacing="-1.5" fill="#0F172A">XX Link</text>
</svg>
"""

# Canonical motif paths in 512x512 coordinates: list of (commands)
# Commands are ('M', x, y), ('L', x, y), ('Q', cx, cy, x, y)
FACET_PATH = [
    ('M', 319.96, 235.00),
    ('Q', 324.46, 235.00, 322.23, 238.91),
    ('L', 302.80, 273.09),
    ('Q', 300.57, 277.00, 296.07, 277.00),
    ('L', 215.93, 277.00),
    ('Q', 211.43, 277.00, 209.20, 273.09),
    ('L', 189.77, 238.91),
    ('Q', 187.54, 235.00, 192.04, 235.00),
]

WHITE_PATHS = [
    [
        ('M', 128.93, 358.00),
        ('Q', 133.43, 358.00, 135.66, 354.09),
        ('L', 162.75, 306.44),
        ('Q', 164.97, 302.53, 162.75, 298.62),
        ('L', 144.77, 266.99),
        ('Q', 142.54, 263.08, 140.32, 266.99),
        ('L', 90.79, 354.09),
        ('Q', 88.57, 358.00, 93.07, 358.00),
    ],
    [
        ('M', 202.85, 228.00),
        ('Q', 207.35, 228.00, 209.58, 224.09),
        ('L', 247.21, 157.91),
        ('Q', 249.43, 154.00, 244.93, 154.00),
        ('L', 209.07, 154.00),
        ('Q', 204.57, 154.00, 202.34, 157.91),
        ('L', 175.25, 205.56),
        ('Q', 173.03, 209.47, 175.25, 213.38),
        ('L', 181.34, 224.09),
        ('Q', 183.56, 228.00, 188.06, 228.00),
    ],
    [
        ('M', 367.23, 266.99),
        ('Q', 369.46, 263.08, 371.68, 266.99),
        ('L', 421.21, 354.09),
        ('Q', 423.43, 358.00, 418.93, 358.00),
        ('L', 383.07, 358.00),
        ('Q', 378.57, 358.00, 376.34, 354.09),
        ('L', 349.25, 306.44),
        ('Q', 347.03, 302.53, 349.25, 298.62),
    ],
    [
        ('M', 336.75, 205.56),
        ('Q', 338.97, 209.47, 336.75, 213.38),
        ('L', 330.66, 224.09),
        ('Q', 328.44, 228.00, 323.94, 228.00),
        ('L', 309.15, 228.00),
        ('Q', 304.65, 228.00, 302.42, 224.09),
        ('L', 264.79, 157.91),
        ('Q', 262.57, 154.00, 267.07, 154.00),
        ('L', 302.93, 154.00),
        ('Q', 307.43, 154.00, 309.66, 157.91),
    ],
    [
        ('M', 90.79, 157.91),
        ('Q', 88.57, 154.00, 93.07, 154.00),
        ('L', 128.93, 154.00),
        ('Q', 133.43, 154.00, 135.66, 157.91),
        ('L', 247.21, 354.09),
        ('Q', 249.43, 358.00, 244.93, 358.00),
        ('L', 209.07, 358.00),
        ('Q', 204.57, 358.00, 202.34, 354.09),
    ],
    [
        ('M', 264.79, 354.09),
        ('Q', 262.57, 358.00, 267.07, 358.00),
        ('L', 302.93, 358.00),
        ('Q', 307.43, 358.00, 309.66, 354.09),
        ('L', 421.21, 157.91),
        ('Q', 423.43, 154.00, 418.93, 154.00),
        ('L', 383.07, 154.00),
        ('Q', 378.57, 154.00, 376.34, 157.91),
    ],
]

BG_START = (14, 21, 37, 255)      # #0E1525
BG_END = (23, 37, 66, 255)        # #172542
GLOW_CYAN = (56, 189, 248)        # #38BDF8
FACET_START = (56, 189, 248, 255) # #38BDF8
FACET_END = (59, 130, 246, 255)   # #3B82F6


def _lerp_rgba(
    c1: tuple[int, int, int, int], c2: tuple[int, int, int, int], t: float
) -> tuple[int, int, int, int]:
    t = max(0.0, min(1.0, t))
    return (
        int(round(c1[0] + (c2[0] - c1[0]) * t)),
        int(round(c1[1] + (c2[1] - c1[1]) * t)),
        int(round(c1[2] + (c2[2] - c1[2]) * t)),
        int(round(c1[3] + (c2[3] - c1[3]) * t)),
    )


def _flatten_path(
    cmds: list[tuple],
    scale: float,
    tx: float = 0.0,
    ty: float = 0.0,
    steps: int = 12,
) -> list[tuple[float, float]]:
    pts: list[tuple[float, float]] = []
    cur = (0.0, 0.0)
    for cmd in cmds:
        op = cmd[0]
        if op == 'M':
            cur = (cmd[1], cmd[2])
            pts.append((cur[0] * scale + tx, cur[1] * scale + ty))
        elif op == 'L':
            cur = (cmd[1], cmd[2])
            pts.append((cur[0] * scale + tx, cur[1] * scale + ty))
        elif op == 'Q':
            cx, cy, nx, ny = cmd[1], cmd[2], cmd[3], cmd[4]
            x0, y0 = cur
            for i in range(1, steps + 1):
                t = i / steps
                u = 1.0 - t
                px = u * u * x0 + 2 * u * t * cx + t * t * nx
                py = u * u * y0 + 2 * u * t * cy + t * t * ny
                pts.append((px * scale + tx, py * scale + ty))
            cur = (nx, ny)
    return pts


def _squircle_points(
    cx: float, cy: float, radius: float, power: float = 4.6, segments: int = 160
) -> list[tuple[float, float]]:
    pts: list[tuple[float, float]] = []
    exp = 2.0 / power
    for i in range(segments):
        theta = (2.0 * math.pi * i) / segments
        ct = math.cos(theta)
        st = math.sin(theta)
        x = cx + radius * math.copysign(abs(ct) ** exp, ct)
        y = cy + radius * math.copysign(abs(st) ** exp, st)
        pts.append((x, y))
    return pts


def _make_linear_gradient(
    size: int,
    c1: tuple[int, int, int, int],
    c2: tuple[int, int, int, int],
    x0: float,
    y0: float,
    x1: float,
    y1: float,
) -> Image.Image:
    sample = min(size, 192)
    img = Image.new("RGBA", (sample, sample))
    px = img.load()
    dx = x1 - x0
    dy = y1 - y0
    denom = dx * dx + dy * dy
    if denom <= 1e-9:
        denom = 1.0
    for py_i in range(sample):
        ny = py_i / max(1, sample - 1)
        for px_i in range(sample):
            nx = px_i / max(1, sample - 1)
            t = ((nx - x0) * dx + (ny - y0) * dy) / denom
            px[px_i, py_i] = _lerp_rgba(c1, c2, t)
    return img.resize((size, size), Image.Resampling.BILINEAR)


def _make_radial_glow(
    size: int,
    rgb: tuple[int, int, int],
    max_alpha: float,
    cx: float,
    cy: float,
    rx: float,
    ry: float,
) -> Image.Image:
    sample = min(size, 192)
    img = Image.new("RGBA", (sample, sample))
    px = img.load()
    for py_i in range(sample):
        ny = py_i / max(1, sample - 1)
        dy = (ny - cy) / max(1e-6, ry)
        for px_i in range(sample):
            nx = px_i / max(1, sample - 1)
            dx = (nx - cx) / max(1e-6, rx)
            dist = math.sqrt(dx * dx + dy * dy)
            alpha = max(0.0, 1.0 - dist) * max_alpha
            px[px_i, py_i] = (rgb[0], rgb[1], rgb[2], int(round(alpha * 255)))
    return img.resize((size, size), Image.Resampling.BILINEAR)


def _draw_motif_onto(
    canvas: Image.Image,
    scale: float,
    tx: float,
    ty: float,
    facet_color_mode: str = "gradient",
    monochrome_rgb: tuple[int, int, int] = (255, 255, 255),
) -> None:
    size = canvas.size[0]
    if facet_color_mode == "gradient":
        facet_mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(facet_mask).polygon(
            _flatten_path(FACET_PATH, scale, tx, ty), fill=255
        )
        grad = _make_linear_gradient(size, FACET_START, FACET_END, 0.35, 0.44, 0.65, 0.56)
        layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        layer.paste(grad, (0, 0), facet_mask)
        canvas.alpha_composite(layer)

        draw = ImageDraw.Draw(canvas)
        for path in WHITE_PATHS:
            draw.polygon(_flatten_path(path, scale, tx, ty), fill=(255, 255, 255, 255))
    else:
        draw = ImageDraw.Draw(canvas)
        fill = (monochrome_rgb[0], monochrome_rgb[1], monochrome_rgb[2], 255)
        draw.polygon(_flatten_path(FACET_PATH, scale, tx, ty), fill=fill)
        for path in WHITE_PATHS:
            draw.polygon(_flatten_path(path, scale, tx, ty), fill=fill)


def render_icon(target_size: int, shape: str = "squircle") -> Image.Image:
    """Render crisp XX Link artwork at supersampled resolution."""
    ss_scale = 4 if target_size <= 256 else 2
    ss = target_size * ss_scale
    canvas = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))

    if shape in ("squircle", "mac_squircle", "round"):
        if shape == "mac_squircle":
            pad_ratio = 44.0 / 512.0
        elif shape == "squircle":
            pad_ratio = 16.0 / 512.0
        else:
            pad_ratio = 12.0 / 512.0

        radius_px = ss * (0.5 - pad_ratio)
        cx = ss * 0.5
        cy = ss * 0.5

        bg_grad = _make_linear_gradient(ss, BG_START, BG_END, 0.15, 0.0, 0.85, 1.0)
        glow_center = _make_radial_glow(ss, GLOW_CYAN, 0.10, 0.5, 0.5, 0.46, 0.46)
        sheen_top = _make_radial_glow(ss, (255, 255, 255), 0.11, 0.5, 0.08, 0.43, 0.25)

        surface = bg_grad
        surface = Image.alpha_composite(surface, glow_center)
        surface = Image.alpha_composite(surface, sheen_top)

        # Draw inner rim highlight onto surface BEFORE clipping to the squircle/circle mask
        # so anti-aliased stroke pixels never bleed outside the silhouette.
        rim_w = max(2, int(round(ss * (3.0 / 512.0))))
        rim_overlay = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
        rim_draw = ImageDraw.Draw(rim_overlay)
        if shape == "round":
            m_rim = ss * pad_ratio + rim_w * 0.5
            rim_draw.ellipse([m_rim, m_rim, ss - m_rim, ss - m_rim], outline=(255, 255, 255, 42), width=rim_w)
        else:
            rim_pts = _squircle_points(cx, cy, radius_px - rim_w * 0.5)
            rim_pts.append(rim_pts[0])
            rim_draw.line(rim_pts, fill=(255, 255, 255, 42), width=rim_w, joint="curve")
        surface = Image.alpha_composite(surface, rim_overlay)

        mask = Image.new("L", (ss, ss), 0)
        mask_draw = ImageDraw.Draw(mask)
        if shape == "round":
            m = ss * pad_ratio
            mask_draw.ellipse([m, m, ss - m, ss - m], fill=255)
        else:
            mask_draw.polygon(_squircle_points(cx, cy, radius_px), fill=255)

        if shape == "mac_squircle":
            shadow_alpha = ImageChops.multiply(
                mask, Image.new("L", (ss, ss), 76)
            )
            shadow = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
            shadow.paste((0, 0, 0, 255), (0, int(round(ss * 0.016))), shadow_alpha)
            shadow = shadow.filter(ImageFilter.GaussianBlur(radius=ss * 0.024))
            canvas.alpha_composite(shadow)

        bg_layer = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
        bg_layer.paste(surface, (0, 0), mask)
        canvas.alpha_composite(bg_layer)

        if shape == "mac_squircle":
            motif_factor = (512.0 - 2.0 * 44.0) / 480.0
            motif_scale = (ss / 512.0) * motif_factor
            offset = (ss - 512.0 * motif_scale) * 0.5
            _draw_motif_onto(canvas, motif_scale, offset, offset, "gradient")
        else:
            motif_scale = ss / 512.0
            _draw_motif_onto(canvas, motif_scale, 0.0, 0.0, "gradient")

    elif shape == "foreground":
        # Adaptive icon 66/108 safe zone (~61%)
        motif_scale = (ss / 512.0) * 0.62
        offset = (ss - 512.0 * motif_scale) * 0.5
        _draw_motif_onto(canvas, motif_scale, offset, offset, "gradient")

    elif shape == "adaptive_monochrome":
        motif_scale = (ss / 512.0) * 0.62
        offset = (ss - 512.0 * motif_scale) * 0.5
        _draw_motif_onto(canvas, motif_scale, offset, offset, "monochrome", (255, 255, 255))

    elif shape == "stat_logo":
        # Tight pure-whiteXX mark for Android notification status icon
        motif_scale = (ss / 512.0) * 1.18
        offset = (ss - 512.0 * motif_scale) * 0.5
        _draw_motif_onto(canvas, motif_scale, offset, offset, "monochrome", (255, 255, 255))

    elif shape == "mac_tray_dark":
        motif_scale = (ss / 512.0) * 1.22
        offset = (ss - 512.0 * motif_scale) * 0.5
        _draw_motif_onto(canvas, motif_scale, offset, offset, "monochrome", (15, 23, 42))

    elif shape == "mac_tray_light":
        motif_scale = (ss / 512.0) * 1.22
        offset = (ss - 512.0 * motif_scale) * 0.5
        _draw_motif_onto(canvas, motif_scale, offset, offset, "monochrome", (255, 255, 255))

    else:
        raise ValueError(f"Unknown icon shape: {shape}")

    return canvas.resize((target_size, target_size), Image.Resampling.LANCZOS)


def _encode_bmp_dib_icon_entry(img: Image.Image) -> bytes:
    """Encode an RGBA image as a 32-bit BGRA BMP DIB + 1-bit AND mask for Windows ICO."""
    w, h = img.size
    rgba = img.convert("RGBA")
    raw = rgba.tobytes()

    # BITMAPINFOHEADER (40 bytes): biHeight must be h * 2 (XOR + AND)
    row_xor_bytes = w * 4
    row_and_bytes = ((w + 31) // 32) * 4
    xor_data = bytearray(row_xor_bytes * h)
    and_data = bytearray(row_and_bytes * h)

    # Bottom-up row order required by ICO DIB format
    for y in range(h):
        src_y = h - 1 - y
        src_row_off = src_y * row_xor_bytes
        dst_row_off = y * row_xor_bytes
        and_row_off = y * row_and_bytes
        for x in range(w):
            p = src_row_off + x * 4
            r, g, b, a = raw[p], raw[p + 1], raw[p + 2], raw[p + 3]
            q = dst_row_off + x * 4
            xor_data[q] = b
            xor_data[q + 1] = g
            xor_data[q + 2] = r
            xor_data[q + 3] = a
            if a < 128:
                and_data[and_row_off + (x >> 3)] |= 0x80 >> (x & 7)

    bi_size_image = len(xor_data) + len(and_data)
    header = struct.pack(
        "<IiiHHIIiiII",
        40,            # biSize
        w,             # biWidth
        h * 2,         # biHeight (XOR + AND)
        1,             # biPlanes
        32,            # biBitCount
        0,             # biCompression (BI_RGB)
        bi_size_image, # biSizeImage
        0, 0, 0, 0,
    )
    return header + bytes(xor_data) + bytes(and_data)


def _encode_png_icon_entry(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.convert("RGBA").save(buf, format="PNG")
    return buf.getvalue()


def save_hybrid_ico(
    path: Path,
    sizes: list[int],
    bmp_below: int = 256,
) -> None:
    """Write a Windows-standard ICO with BMP DIB for <=128 and PNG for 256."""
    payloads: list[tuple[int, bytes]] = []
    for s in sizes:
        im = render_icon(s, shape="squircle")
        payload = _encode_png_icon_entry(im) if s >= bmp_below else _encode_bmp_dib_icon_entry(im)
        payloads.append((s, payload))

    count = len(payloads)
    header = struct.pack("<HHH", 0, 1, count)
    offset = 6 + count * 16
    dir_entries = bytearray()
    for s, payload in payloads:
        w_byte = 0 if s >= 256 else s
        h_byte = 0 if s >= 256 else s
        dir_entries.extend(
            struct.pack("<BBBBHHII", w_byte, h_byte, 0, 0, 1, 32, len(payload), offset)
        )
        offset += len(payload)

    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(header)
        f.write(dir_entries)
        for _, payload in payloads:
            f.write(payload)


def save_png(path: Path, size: int, shape: str = "squircle") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    render_icon(size, shape=shape).save(path, format="PNG")


def save_svg(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8", newline="\n")


def _copy_bytes(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    data = src.read_bytes()
    try:
        dst.write_bytes(data)
    except OSError:
        if dst.exists():
            dst.unlink()
        dst.write_bytes(data)


def main() -> None:
    ico_sizes = [16, 24, 32, 48, 64, 128, 256]

    # SVGs
    save_svg(ROOT / "flutter" / "assets" / "icon.svg", CANONICAL_ICON_SVG)
    save_svg(ROOT / "res" / "logo.svg", CANONICAL_ICON_SVG)
    save_svg(ROOT / "res" / "scalable.svg", CANONICAL_ICON_SVG)
    save_svg(ROOT / "res" / "logo-header.svg", HEADER_LOGO_SVG)

    # Desktop & shared PNG assets
    save_png(ROOT / "res" / "icon.png", 1024, "squircle")
    save_png(ROOT / "res" / "mac-icon.png", 1024, "mac_squircle")
    save_png(ROOT / "res" / "32x32.png", 32, "squircle")
    save_png(ROOT / "res" / "64x64.png", 64, "squircle")
    save_png(ROOT / "res" / "128x128.png", 128, "squircle")
    save_png(ROOT / "res" / "128x128@2x.png", 256, "squircle")
    save_png(ROOT / "res" / "mac-tray-dark-x2.png", 44, "mac_tray_dark")
    save_png(ROOT / "res" / "mac-tray-light-x2.png", 44, "mac_tray_light")

    # Hybrid Windows ICO assets (BMP DIB for 16..128, PNG for 256)
    res_ico = ROOT / "res" / "icon.ico"
    save_hybrid_ico(res_ico, ico_sizes, bmp_below=256)
    save_hybrid_ico(ROOT / "res" / "tray-icon.ico", [16, 24, 32, 48], bmp_below=512)

    # Windows runner, plugin, and Flutter runtime custom icon
    runner_ico = ROOT / "flutter" / "windows" / "runner" / "resources" / "app_icon.ico"
    flutter_ico = ROOT / "flutter" / "assets" / "icon.ico"
    _copy_bytes(res_ico, runner_ico)
    _copy_bytes(res_ico, flutter_ico)
    save_png(ROOT / "flutter" / "assets" / "icon.png", 512, "squircle")

    dmw_ico = (
        ROOT
        / "flutter"
        / "windows"
        / "flutter"
        / "ephemeral"
        / ".plugin_symlinks"
        / "desktop_multi_window"
        / "windows"
        / "resources"
        / "app_icon.ico"
    )
    if dmw_ico.parent.exists():
        _copy_bytes(res_ico, dmw_ico)

    # Android mipmaps + adaptive icon background
    android_res = ROOT / "flutter" / "android" / "app" / "src" / "main" / "res"
    densities = {
        "mdpi": (48, 108, 24),
        "hdpi": (72, 162, 36),
        "xhdpi": (96, 216, 48),
        "xxhdpi": (144, 324, 72),
        "xxxhdpi": (192, 432, 96),
    }
    for density, (launcher_px, fg_px, stat_px) in densities.items():
        mip_dir = android_res / f"mipmap-{density}"
        save_png(mip_dir / "ic_launcher.png", launcher_px, "squircle")
        save_png(mip_dir / "ic_launcher_round.png", launcher_px, "round")
        save_png(mip_dir / "ic_launcher_foreground.png", fg_px, "foreground")
        save_png(mip_dir / "ic_launcher_monochrome.png", fg_px, "adaptive_monochrome")
        save_png(mip_dir / "ic_stat_logo.png", stat_px, "stat_logo")

    bg_xml = android_res / "values" / "ic_launcher_background.xml"
    bg_xml.parent.mkdir(parents=True, exist_ok=True)
    bg_xml.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        '    <color name="ic_launcher_background">#0E1525</color>\n'
        "</resources>\n",
        encoding="utf-8",
        newline="\n",
    )

    print("Generated all XX Link icon assets successfully.")


if __name__ == "__main__":
    main()
