// Compile alongside the archived Rust formatter, independent of the application.
mod highlight {
    #[derive(Clone, Copy, PartialEq)]
    pub enum LanguageId { PlainText, Json, Rust, TypeScript, Markdown }
}
mod format;
use highlight::LanguageId::*;

fn main() {
    let lang = match std::env::args().nth(1).as_deref() {
        Some("plain") => PlainText,
        Some("json") => Json,
        Some("rust") => Rust,
        Some("typescript") => TypeScript,
        Some("markdown") => Markdown,
        _ => panic!("missing or unknown formatter"),
    };
    let text = std::io::read_to_string(std::io::stdin()).unwrap();
    match format::format_document_checked(lang, &text) {
        Ok(output) => print!("{output}"),
        Err(e) => {
            eprintln!("{}", e.offset);
            std::process::exit(2);
        }
    }
}
