"""Loopback-only Envoy integration test. Requires h2 and aioquic."""
import asyncio
import ssl
from pathlib import Path
from aioquic.asyncio import connect, QuicConnectionProtocol
from aioquic.h3.connection import H3Connection
from aioquic.h3.events import HeadersReceived, DataReceived, DatagramReceived
from aioquic.quic.configuration import QuicConfiguration
from h2.connection import H2Connection
from h2.events import ResponseReceived, DataReceived as H2Data

HOST = '127.0.0.1'
PORT = 19444
PING = b'ping'
CAPSULE = b'\x00\x05\x00' + PING


async def echo(reader, writer):
    writer.write(await reader.read(32))
    await writer.drain()
    writer.close()


class UDP(asyncio.DatagramProtocol):
    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        self.transport.sendto(data, addr)


def headers(port, udp, authorized):
    result = [(b':method', b'CONNECT')]
    if udp:
        result += [(b':scheme', b'https'), (b':authority', b'localhost:19444'),
                   (b':protocol', b'connect-udp'),
                   (b':path', f'/.well-known/masque/udp/{HOST}/{port}/'.encode()),
                   (b'capsule-protocol', b'?1')]
    else:
        result.append((b':authority', f'{HOST}:{port}'.encode()))
    result.append((b'authorization', Path('auth').read_bytes().strip() if authorized else b'invalid'))
    return result


async def h2(port, udp, authorized):
    ctx = ssl.create_default_context(cafile='cert.pem')
    ctx.set_alpn_protocols(['h2'])
    reader, writer = await asyncio.open_connection(HOST, PORT, ssl=ctx, server_hostname='localhost')
    try:
        conn = H2Connection()
        conn.initiate_connection()
        conn.send_headers(1, headers(port, udp, authorized))
        writer.write(conn.data_to_send())
        received = b''
        while data := await reader.read(65535):
            for event in conn.receive_data(data):
                if isinstance(event, ResponseReceived):
                    status = dict(event.headers)[b':status']
                    assert status == (b'200' if authorized else b'403'), status
                    if not authorized:
                        return
                    conn.send_data(1, CAPSULE if udp else PING)
                if isinstance(event, H2Data):
                    received += event.data
                    if received == (CAPSULE if udp else PING):
                        return
            writer.write(conn.data_to_send())
        raise EOFError(received)
    finally:
        writer.close()


class Client(QuicConnectionProtocol):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.http = H3Connection(self._quic, enable_datagrams=True)
        self.queue = asyncio.Queue()

    def quic_event_received(self, event):
        for item in self.http.handle_event(event):
            self.queue.put_nowait(item)


async def h3(port, udp, authorized):
    cfg = QuicConfiguration(is_client=True, alpn_protocols=['h3'], server_name='localhost',
                            cafile='cert.pem', max_datagram_frame_size=65536)
    async with connect(HOST, PORT, configuration=cfg, create_protocol=Client) as c:
        c.http.send_headers(0, headers(port, udp, authorized))
        c.transmit()
        while True:
            event = await c.queue.get()
            if isinstance(event, HeadersReceived):
                status = dict(event.headers)[b':status']
                assert status == (b'200' if authorized else b'403'), status
                if not authorized:
                    return
                if udp:
                    c.http.send_datagram(0, b'\x00' + PING)
                else:
                    c.http.send_data(0, PING, False)
                c.transmit()
            if isinstance(event, (DataReceived, DatagramReceived)):
                assert event.data == (b'\x00' + PING if udp else PING), event
                return


async def main():
    tcp = await asyncio.start_server(echo, HOST, 0)
    transport, _ = await asyncio.get_running_loop().create_datagram_endpoint(UDP, local_addr=(HOST, 0))
    failures = 0
    for protocol in (h2, h3):
        for udp in (False, True):
            port = transport.get_extra_info('sockname')[1] if udp else tcp.sockets[0].getsockname()[1]
            for authorized in (False, True):
                print(protocol.__name__, 'udp' if udp else 'tcp', 'echo' if authorized else 'reject', end=' ')
                try:
                    await asyncio.wait_for(protocol(port, udp, authorized), 3)
                    print('OK')
                except Exception as exc:
                    print(repr(exc))
                    failures += 1
    transport.close()
    tcp.close()
    raise SystemExit(failures)


asyncio.run(main())
