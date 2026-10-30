// Spike: renders one PlantUML diagram with plantuml.rs, for layout-compare.sh.
// Reads the source on standard input and writes the SVG to standard output.
// On an error or a panic it writes a short message to standard error and
// exits with status 1. plantuml.rs has no command line program of its own.
// build-plantuml-rs.sh builds this file against a pinned plantuml.rs source.
use std::io::{Read, Write};

fn main() {
    let mut source = String::new();
    if let Err(e) = std::io::stdin().read_to_string(&mut source) {
        eprintln!("cannot read the source: {e}");
        std::process::exit(1);
    }
    std::panic::set_hook(Box::new(|_| {}));
    let result = std::panic::catch_unwind(|| plantuml_engine::render_svg(&source));
    match result {
        Ok(Ok(svg)) => {
            std::io::stdout().write_all(svg.as_bytes()).unwrap();
        }
        Ok(Err(e)) => {
            eprintln!("plantuml.rs error: {e:?}");
            std::process::exit(1);
        }
        Err(panic) => {
            let message = panic
                .downcast_ref::<String>()
                .cloned()
                .or_else(|| panic.downcast_ref::<&str>().map(|s| (*s).to_string()))
                .unwrap_or_default();
            eprintln!("plantuml.rs panicked: {message}");
            std::process::exit(1);
        }
    }
}
