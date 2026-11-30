"""Opt-in hardware probe. Never installs WDA, logs screen contents, or stores credentials."""
import argparse
import asyncio
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Sources/UnRealConsole/Resources'))
from device_bridge import location_session

from remote_rpc import request

async def probe(args):
    report = {'screen': False, 'home_button': False, 'location_updates': 0, 'location_cleared': None}
    started = time.monotonic()
    async def control():
        screen = await request(args.socket, args.udid, 'screenshot', region=None)
        if screen.get('kind') != 'image' or not screen.get('jpeg_base64'):
            raise RuntimeError('No screenshot returned')
        report['screen'] = True
        await request(args.socket, args.udid, 'press_button', button='home')
        report['home_button'] = True
    if args.exercise_location:
        async with location_session(args.udid) as location:
            try:
                async def update():
                    for i in range(args.samples):
                        await asyncio.wait_for(location.set(37.387769 + i * .000001, 117.982438), 10)
                        report['location_updates'] += 1
                        await asyncio.sleep(1)
                async with asyncio.TaskGroup() as group:
                    group.create_task(update())
                    group.create_task(control())
            finally:
                await asyncio.wait_for(location.clear(), 10)
                report['location_cleared'] = True
    else:
        await control()
    report['elapsed_seconds'] = round(time.monotonic() - started, 2)
    report['scope'] = 'short smoke test; not a 30-minute acceptance test or iOS 26 validation'
    return report

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--socket', required=True)
    parser.add_argument('--udid', required=True)
    parser.add_argument('--exercise-location', action='store_true', help='Temporarily change GPS; clear in finally')
    parser.add_argument('--samples', type=int, default=10, choices=range(1, 61))
    args = parser.parse_args()
    try:
        print(json.dumps(asyncio.run(probe(args)), ensure_ascii=False))
    except Exception as error:
        print(json.dumps({'ok': False, 'error': str(error), 'note': 'Confirm real location on the phone if cleanup failed'}))
        raise SystemExit(1)
