//! PostgreSQL's text format for COPY: a line for each row, tabs between the columns, \N where there is nothing.

use std::fs::File;
use std::io::{BufWriter, Error, Write};
use std::path::Path;

pub struct Table {
    file: BufWriter<File>,
    line: Vec<u8>,
    /// Writing goes on after an error, and [`Table::finish`] tells about the first one.
    error: Option<Error>,
}

impl Table {
    pub fn new(path: &Path) -> Result<Self, Error> {
        Ok(Self { file: BufWriter::with_capacity(1 << 20, File::create(path)?), line: Vec::new(), error: None })
    }

    pub fn row(&mut self, cells: &[Option<i64>]) {
        for (n, cell) in cells.iter().enumerate() {
            if n > 0 {
                self.line.push(b'\t');
            }
            match cell {
                // Writing to a vector cannot fail.
                Some(number) => _ = write!(self.line, "{number}"),
                None => self.line.extend_from_slice(b"\\N"),
            }
        }
        self.end();
    }

    /// The same with a text as the last column
    pub fn text_row(&mut self, cells: &[Option<i64>], text: &str) {
        self.row_without_end(cells);
        for byte in text.bytes() {
            match byte {
                b'\\' => self.line.extend_from_slice(b"\\\\"),
                b'\t' => self.line.extend_from_slice(b"\\t"),
                b'\n' => self.line.extend_from_slice(b"\\n"),
                b'\r' => self.line.extend_from_slice(b"\\r"),
                _ => self.line.push(byte),
            }
        }
        self.end();
    }

    fn row_without_end(&mut self, cells: &[Option<i64>]) {
        for cell in cells {
            match cell {
                Some(number) => _ = write!(self.line, "{number}\t"),
                None => self.line.extend_from_slice(b"\\N\t"),
            }
        }
    }

    fn end(&mut self) {
        self.line.push(b'\n');
        if let Err(why) = self.file.write_all(&self.line) {
            self.error.get_or_insert(why);
        }
        self.line.clear();
    }

    pub fn finish(mut self) -> Result<(), String> {
        if let Err(why) = self.file.flush() {
            self.error.get_or_insert(why);
        }
        self.error.map_or(Ok(()), |why| Err(why.to_string()))
    }
}
