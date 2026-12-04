//! Wake-on-LAN with the data the Mac sends at session start (`wakeInfo`, D19). Only private IPv4
//! addresses and a subnet broadcast are used, so a Mac cannot make us send packets elsewhere (D22).

use serde::Deserialize;
use std::net::{Ipv4Addr, SocketAddrV4, UdpSocket};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WakeInterface {
    mac_address: String,
    ipv4: String,
    broadcast: Option<String>,
}

#[derive(Deserialize)]
struct WakeInfo {
    interfaces: Vec<WakeInterface>,
}

pub fn is_private_ipv4(address: &str) -> bool {
    let Ok(ip) = address.parse::<Ipv4Addr>() else { return false };
    let o = ip.octets();
    matches!((o[0], o[1]), (10, _) | (192, 168) | (169, 254) | (172, 16..=31))
}

pub fn magic_packet(mac: &str) -> Option<Vec<u8>> {
    let parts: Vec<&str> = mac.split(':').collect();
    if parts.len() != 6 {
        return None;
    }
    let bytes: Option<Vec<u8>> = parts.iter().map(|p| if p.len() == 2 { u8::from_str_radix(p, 16).ok() } else { None }).collect();
    let bytes = bytes?;
    let mut packet = vec![0xFF; 6];
    for _ in 0..16 {
        packet.extend_from_slice(&bytes);
    }
    Some(packet)
}

/// Sends magic packets for every valid interface; returns how many went out.
pub fn wake(info: &serde_json::Value) -> Result<usize, String> {
    let info: WakeInfo = serde_json::from_value(info.clone()).map_err(|e| e.to_string())?;
    let socket = UdpSocket::bind("0.0.0.0:0").map_err(|e| e.to_string())?;
    socket.set_broadcast(true).map_err(|e| e.to_string())?;
    let mut sent = 0;
    for interface in info.interfaces.iter().take(4) {
        let Some(packet) = magic_packet(&interface.mac_address) else { continue };
        if !is_private_ipv4(&interface.ipv4) {
            continue;
        }
        let mut targets = vec![interface.ipv4.clone()];
        if let Some(broadcast) = &interface.broadcast {
            let same_net = broadcast.split('.').take(2).eq(interface.ipv4.split('.').take(2));
            if is_private_ipv4(broadcast) && same_net {
                targets.push(broadcast.clone());
            }
        }
        targets.push("255.255.255.255".into());
        for target in targets {
            if let Ok(ip) = target.parse::<Ipv4Addr>() {
                if socket.send_to(&packet, SocketAddrV4::new(ip, 9)).is_ok() {
                    sent += 1;
                }
            }
        }
    }
    Ok(sent)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates() {
        assert!(is_private_ipv4("192.168.1.20"));
        assert!(is_private_ipv4("172.20.0.1"));
        assert!(!is_private_ipv4("8.8.8.8"));
        assert!(!is_private_ipv4("192.168.1"));
        assert_eq!(magic_packet("a4:83:e7:12:34:56").unwrap().len(), 102);
        assert!(magic_packet("a4:83:e7:12:34").is_none());
        assert!(magic_packet("zz:83:e7:12:34:56").is_none());
    }
}
