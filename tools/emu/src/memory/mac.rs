use std::collections::VecDeque;

use crate::error::EmuError;
use crate::memory::sdram::Sdram;

/// The multiply and add unit, `rtl/mac/mac_unit.v`; the addresses are listed there.
/// It has no timing here: all rows of a matrix are computed when the program
/// writes the start address.
pub struct Mac {
    x: [i32; 256],
    quads: u32,
    rows: u32,
    results: VecDeque<u32>,
    q: [i32; 8],
    scale: i32,
    dot: i32,
    sum: [i32; 8],
}

/// The hardware keeps 18 bits of a FIXNUM.
fn small(value: u32) -> i32 {
    (value as i32) << 11 >> 14
}

/// The bytes in memory are the numbers + 128.
fn numbers(word: u32) -> [i32; 4] {
    word.to_le_bytes().map(|b| i32::from(b) - 128)
}

impl Mac {
    pub(super) fn contains(addr: u32) -> bool {
        matches!(addr, 0x0020_0000..=0x0020_03FF | 0xFF80..=0xFFFF)
    }

    pub(super) fn init() -> Self {
        Mac {
            x: [0; 256],
            quads: 0,
            rows: 0,
            results: VecDeque::new(),
            q: [0; 8],
            scale: 0,
            dot: 0,
            sum: [0; 8],
        }
    }

    pub(super) fn write(&mut self, addr: u32, value: u32, sdram: &Sdram) -> Result<(), EmuError> {
        let slot = (addr as usize / 4) % 8;
        match addr & !3 {
            0x0020_0000.. => self.x[(addr as usize / 4) % 256] = small(value),
            0xFF80 => self.start(value, sdram)?,
            0xFF84 => self.quads = value & 0x3F,
            0xFF88 => self.rows = value & 0x3FF,
            0xFFC0..=0xFFDC => self.q[slot] = small(value),
            0xFFE0 | 0xFFE4 => {
                let at = slot % 2 * 4;
                let products = numbers(value).into_iter().zip(&self.q[at..]);
                let part: i32 = products.map(|(n, q)| n * q).sum();
                self.dot = if at == 0 { part } else { self.dot + part };
            }
            0xFFE8 => self.scale = small(value),
            0xFFEC => self.sum = [0; 8],
            0xFFF0 | 0xFFF4 => {
                let to = &mut self.sum[slot % 2 * 4..];
                for (sum, n) in to.iter_mut().zip(numbers(value)) {
                    *sum = sum.wrapping_add(self.scale * n);
                }
            }
            _ => return Err(EmuError::AddrOutOfBound { addr }),
        }
        Ok(())
    }

    /// The CPU never waits here.
    pub(super) fn read(&mut self, addr: u32) -> Result<u32, EmuError> {
        match addr & !3 {
            0xFF80 => self
                .results
                .pop_front()
                .ok_or(EmuError::NoMacResult { addr }),
            0xFFC0..=0xFFDC => Ok((self.sum[(addr as usize / 4) % 8] << 3) as u32),
            0xFFE0 => Ok((self.dot << 3) as u32),
            _ => Err(EmuError::ReadWriteOnlyIo { addr }),
        }
    }

    fn start(&mut self, addr: u32, sdram: &Sdram) -> Result<(), EmuError> {
        let mut at = (addr & 0x03FF_FFFF) >> 2;
        let mut next = || {
            at += 1;
            sdram.word(at - 1)
        };
        self.results.clear();
        for _ in 0..self.rows {
            let shift = next()? & 31;
            let mut sum = 0i32;
            for quad in 0..self.quads as usize {
                for (lane, w) in next()?.to_le_bytes().into_iter().enumerate() {
                    let product = i32::from(w as i8) * self.x[4 * quad + lane];
                    sum = sum.wrapping_add(product);
                }
            }
            self.results.push_back((sum >> shift << 3) as u32);
        }
        Ok(())
    }
}
