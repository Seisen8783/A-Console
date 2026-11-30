"""Bounded iphone-control v0.3.3 Unix socket client. Actions are never retried."""
import asyncio
import json


class RemoteError(RuntimeError):
    pass


async def request(socket, udid, operation, *, timeout=30, **fields):
    if not udid or not isinstance(udid, str):
        raise ValueError('An explicit device UDID is required')
    if operation not in {'status', 'screenshot', 'press_button', 'tap', 'swipe', 'long_press', 'type_text'}:
        raise ValueError('Operation is not enabled for A Console')
    reserved = {'op', 'expect_udid', 'cancel_on_close', 'lang'}
    if reserved.intersection(fields):
        raise ValueError('Device binding and protocol fields cannot be overridden')
    payload = json.dumps(dict(fields, op=operation, expect_udid=udid, lang='en', cancel_on_close=True)).encode() + b'\n'
    if len(payload) > 65536:
        raise ValueError('Request exceeds size limit')
    # One total deadline includes connect, writing and reply. Never retry after delivery.
    async with asyncio.timeout(timeout):
        reader, writer = await asyncio.open_unix_connection(socket, limit=8 * 1024 * 1024)
        try:
            writer.write(payload)
            await writer.drain()
            raw = await reader.readline()
            if not raw.endswith(b'\n'):
                raise RemoteError('Remote service closed before a complete response')
            try:
                result = json.loads(raw)
            except (UnicodeDecodeError, ValueError) as error:
                raise RemoteError('Malformed remote service response') from error
            if not isinstance(result, dict) or result.get('kind') not in {'text', 'image', 'error'}:
                raise RemoteError('Unsupported remote service response')
            if result['kind'] == 'error':
                # Do not expose the upstream error, which can include screen or input text.
                raise RemoteError('Remote service rejected this operation; inspect local service status')
            return result
        finally:
            writer.close()
            await writer.wait_closed()
