import os
import asyncio
import time

async def speed_test():
    paths = [
        ("WireGuard", ["--interface", "wg-out"]),
        ("Reality", ["-x", "socks5h://127.0.0.1:10818"]),
        ("WG-HetzNer", ["-x", "socks5h://127.0.0.1:10828"]) if os.getenv("RDNET_HETZ")=="1" else ("Panel", ["-x", "socks5h://127.0.0.1:10808"]),
    ]
    results = []
    for label, options in paths:
        proc = await asyncio.create_subprocess_exec(
            "/usr/bin/curl", "-q", "-4fsS", "--max-time", "75",
            "--connect-timeout", "10", *options, "-o", "/dev/null",
            "-w", "%{size_download} %{time_total} %{time_starttransfer}",
            f"https://speed.cloudflare.com/__down?bytes=10000000&test={time.time_ns()}",
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        output, _ = await proc.communicate()
        if proc.returncode:
            results.append(f"{label} • دانلود کامل نشد")
            continue
        size, elapsed, first = map(float, output.split())
        if size != 10000000 or elapsed <= 0:
            results.append(f"{label} • حجم ناقص")
            continue
        results.append(f"{label} • {80/elapsed:.2f} Mbps • {first*1000:.0f} ms")
    return "\n".join(results)
