//! A signaling channel to one Mac, over the LAN (`lan.rs`) or the iCloud relay (`relay.rs`).
//! Events of every channel go into one queue, tagged with the channel's ID; the controller
//! ignores events of channels it no longer uses.

use crate::proto::messages::SignalMessage;
use tokio::sync::mpsc;

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Route {
    Lan,
    Relay,
}

#[derive(Debug)]
pub enum ChannelEvent {
    /// Ready to send. `remote_key` is the Mac's long-term key proven by the LAN handshake.
    Open { remote_key: Option<[u8; 32]> },
    Message(SignalMessage),
    /// Relay pairing: the Mac's real name, sent along with its reply after the code check.
    HostName(String),
    /// `failure` is set when the connection never got up (e.g. "wrongHost", "handshake").
    Closed { failure: Option<&'static str> },
}

pub type EventSender = mpsc::UnboundedSender<(u64, ChannelEvent)>;

pub enum Outgoing {
    Message(SignalMessage),
    Close,
}

pub struct Channel {
    pub id: u64,
    pub route: Route,
    tx: mpsc::UnboundedSender<Outgoing>,
}

impl Channel {
    pub fn new(id: u64, route: Route) -> (Self, mpsc::UnboundedReceiver<Outgoing>) {
        let (tx, rx) = mpsc::unbounded_channel();
        (Channel { id, route, tx }, rx)
    }

    pub fn send(&self, message: SignalMessage) {
        let _ = self.tx.send(Outgoing::Message(message));
    }

    /// Lets queued messages (e.g. `bye`) go out first.
    pub fn close(&self) {
        let _ = self.tx.send(Outgoing::Close);
    }
}
