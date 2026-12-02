use base64::{Engine, engine::general_purpose::STANDARD};
use boringtun::{noise::{Tunn, TunnResult}, x25519::{PublicKey, StaticSecret}};
use std::{net::{Ipv4Addr, SocketAddrV4, UdpSocket}, time::{Duration, Instant}};

struct Server(em_proxy::ProxyHandle);
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.sender.send(());
        if let Some(thread) = self.0.join_handle.take() { let _ = thread.join(); }
    }
}

#[test]
fn wireguard_handshake_and_local_packet_address_swap() {
    let reservation = UdpSocket::bind("127.0.0.1:0").unwrap();
    let port = reservation.local_addr().unwrap().port();
    drop(reservation);
    let _server = Server(em_proxy::start_loopback(SocketAddrV4::new(Ipv4Addr::LOCALHOST, port)).unwrap());
    let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
    socket.connect((Ipv4Addr::LOCALHOST, port)).unwrap();
    socket.set_read_timeout(Some(Duration::from_secs(2))).unwrap();

    let private: [u8; 32] = STANDARD.decode("AIIeeUDvk3NeAFJ9BWCQvPJize/9WZibMnGJ/0rt5k4=").unwrap().try_into().unwrap();
    let public: [u8; 32] = STANDARD.decode("kHDoekeYhBvfW9a9UQ+UCmpbG423eejTjcjW+DT+JF0=").unwrap().try_into().unwrap();
    let mut client = Tunn::new(StaticSecret::from(private), PublicKey::from(public), None, None, 1, None);

    let mut packet = [0_u8; 28];
    packet[0] = 0x45;
    packet[3] = 28;
    packet[8] = 64;
    packet[9] = 1;
    packet[12..16].copy_from_slice(&[10, 7, 0, 10]);
    packet[16..20].copy_from_slice(&[10, 7, 0, 1]);
    packet[20] = 8;
    packet[22] = 0xf7;
    packet[23] = 0xff;
    let sum: u32 = packet[..20].chunks_exact(2).map(|p| u16::from_be_bytes([p[0], p[1]]) as u32).sum();
    let checksum = !((sum & 0xffff) + (sum >> 16)) as u16;
    packet[10..12].copy_from_slice(&checksum.to_be_bytes());

    let mut output = [0_u8; 4096];
    match client.encapsulate(&packet, &mut output) {
        TunnResult::WriteToNetwork(bytes) => { socket.send(bytes).unwrap(); }
        _ => panic!("client did not start WireGuard handshake"),
    }
    let deadline = Instant::now() + Duration::from_secs(5);
    let mut encrypted = [0_u8; 4096];
    while Instant::now() < deadline {
        let count = socket.recv(&mut encrypted).expect("local relay did not respond");
        let mut input = &encrypted[..count];
        loop {
            match client.decapsulate(Some(Ipv4Addr::LOCALHOST.into()), input, &mut output) {
                TunnResult::WriteToNetwork(bytes) => { socket.send(bytes).unwrap(); }
                TunnResult::WriteToTunnelV4(bytes, _) => {
                    let mut expected = packet;
                    expected[12..16].copy_from_slice(&[10, 7, 0, 1]);
                    expected[16..20].copy_from_slice(&[10, 7, 0, 10]);
                    assert_eq!(bytes, expected);
                    return;
                }
                TunnResult::Done => break,
                TunnResult::Err(error) => panic!("WireGuard relay error: {error:?}"),
                _ => panic!("unexpected IPv6 response"),
            }
            input = &[];
        }
    }
    panic!("no relayed IPv4 packet within deadline");
}
