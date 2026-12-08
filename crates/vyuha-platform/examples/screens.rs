//! Prints what the window system reports: `cargo run -p vyuha-platform --example screens`.
use vyuha_platform::{Desktop, System};

fn main() {
    let system = System::new();
    println!("trusted: {}", system.trusted(false));
    for screen in system.screens() {
        println!("{screen:#?}");
    }
}
