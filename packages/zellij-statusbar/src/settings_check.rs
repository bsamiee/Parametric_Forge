use std::{io, process::ExitCode};

use statusbar::Config;

// --- [COMPOSITION] ---------------------------------------------------------------------

fn main() -> ExitCode {
    let raw = match io::read_to_string(io::stdin()) {
        Ok(raw) => raw,
        Err(error) => {
            eprintln!("statusbar: failed to read stdin: {error}");
            return ExitCode::FAILURE;
        }
    };
    match Config::from_json(&raw) {
        Ok(_) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("statusbar: stdin does not decode: {error}");
            ExitCode::FAILURE
        }
    }
}
