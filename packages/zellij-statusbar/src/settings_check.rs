use std::process::ExitCode;

use statusbar::Config;

// --- [COMPOSITION] ---------------------------------------------------------------------

fn main() -> ExitCode {
    match Config::embedded() {
        Ok(_) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!(
                "statusbar: {} does not decode: {error}",
                env!("STATUSBAR_CONFIG")
            );
            ExitCode::FAILURE
        }
    }
}
