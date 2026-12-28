use crate::error::EmuError;
use crate::memory::{BusContext, BusDevice};

pub const SDRAM_BYTES: usize = 64 * 1024 * 1024;

/// Read-only for the CPU. Holds the words of the data file; anything past the
/// end of the file has no data.
pub struct Sdram(Vec<u32>);

impl Sdram {
    /// The file is the bytes from 0x0400_0000 up, little endian like main memory.
    /// A last word that is not complete is filled with zeros.
    pub fn load(&mut self, bytes: &[u8]) {
        self.0 = bytes
            .chunks(4)
            .map(|chunk| {
                let mut word = [0; 4];
                word[..chunk.len()].copy_from_slice(chunk);
                u32::from_le_bytes(word)
            })
            .collect();
    }

    /// `addr` is the number of the word.
    pub(super) fn word(&self, addr: u32) -> Result<u32, EmuError> {
        self.0
            .get(addr as usize)
            .copied()
            .ok_or(EmuError::NoSdramData {
                addr: (addr << 2) + 0x0400_0000,
            })
    }
}

impl BusDevice for Sdram {
    fn init() -> Self {
        Self(Vec::new())
    }

    fn read(&mut self, addr: u32, _ctx: BusContext) -> Result<Option<u32>, EmuError> {
        self.word(addr).map(Some)
    }

    fn write(&mut self, addr: u32, _ctx: BusContext, _value: u32) -> Result<(), EmuError> {
        Err(EmuError::WriteSdram {
            addr: (addr << 2) + 0x0400_0000,
        })
    }

    fn peek(&self, addr: u32, _ctx: BusContext) -> Result<Option<u32>, EmuError> {
        self.word(addr).map(Some)
    }
}
