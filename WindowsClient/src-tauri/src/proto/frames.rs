//! Length-prefixed TCP frames of the LAN signaling (docs/PROTOCOL.md §3).

use tokio::io::{AsyncReadExt, AsyncWriteExt};

/// Signaling messages are small; an unauthenticated peer must not make us buffer gigabytes.
pub const MAX_FRAME: usize = 256 * 1024;

pub fn encode(body: &[u8]) -> Vec<u8> {
    let mut frame = (body.len() as u32).to_be_bytes().to_vec();
    frame.extend_from_slice(body);
    frame
}

pub async fn read<R: AsyncReadExt + Unpin>(reader: &mut R) -> std::io::Result<Vec<u8>> {
    let mut header = [0u8; 4];
    reader.read_exact(&mut header).await?;
    let length = u32::from_be_bytes(header) as usize;
    if length == 0 || length > MAX_FRAME {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, "frame length out of range"));
    }
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body).await?;
    Ok(body)
}

pub async fn write<W: AsyncWriteExt + Unpin>(writer: &mut W, body: &[u8]) -> std::io::Result<()> {
    if body.is_empty() || body.len() > MAX_FRAME {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "frame length out of range"));
    }
    writer.write_all(&encode(body)).await?;
    writer.flush().await
}
