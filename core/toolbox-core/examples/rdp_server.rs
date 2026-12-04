//! A local RDP server for trying the app without a Windows host.
//!
//!     cargo run --example rdp_server --features test-support -- [--port 3390]
//!         [--graphics-pipeline] [--paste] [--copy-text <text>] [--pointers]
//!         [--end-after <secs>] [--sign-out-after <secs>]
//!
//! Logs in with user "demo" / password "secret" over NLA, shows a green
//! desktop with a wandering block, and honours resize requests.
//!
//! `--graphics-pipeline` offers the graphics pipeline: a client that takes
//! it also gets an H.264 picture in the top-left corner. `--paste` plays a
//! user pasting on the remote side: whatever the client announces on its
//! clipboard is asked for, and its size is logged (never its contents).
//! `--copy-text` copies that text on the remote side once a client's
//! clipboard channel is open. `--pointers` changes the pointer the way a
//! desktop does as the mouse moves: two arrows in the left third of the
//! desktop (and whenever a session starts), the standard arrow in the
//! middle, no pointer in the right third.
//!
//! `--end-after` ends every session that many seconds after it started,
//! the way a host does over its idle time limit: it says why and closes
//! the connection. `--sign-out-after` does the same as a user signing out.
//! The app keeps the pane of the first to be connected again, and closes
//! the pane of the second.
//!
//! Keys are logged as they arrive, as scancodes (`key: down 1d`, with `e0`
//! before the code of an extended key): this is how to see what a shortcut
//! pressed on the Mac came to. Do not type anything into this server that
//! should not be in its log.

use std::time::{Duration, Instant};

use ironrdp::server::{KeyboardEvent, MouseEvent};

const CF_UNICODETEXT: u32 = 13;

/// Where the client is to keep the two-arrow shape.
const ARROWS_CACHE_INDEX: u16 = 1;
const ARROWS_SIZE: u16 = 32;

/// A pointer for moving an edge left or right: a white bar with an arrow
/// head at each end, outlined in black, as RGBA rows from the top. The hot
/// spot is the middle.
fn two_arrows() -> Vec<u8> {
    let size = i32::from(ARROWS_SIZE);
    let middle = size / 2;
    // How far the shape reaches above and below the middle row at `x`.
    let reach = |x: i32| -> i32 {
        let from_end = x.min(size - 1 - x) - 2;
        match from_end {
            i32::MIN..=-1 => -1,
            0..=6 => from_end,
            _ => 1,
        }
    };
    let mut pixels = Vec::with_capacity((size * size * 4) as usize);
    for y in 0..size {
        for x in 0..size {
            let inside = |x: i32, y: i32| (0..size).contains(&x) && (y - middle).abs() <= reach(x);
            let pixel: [u8; 4] = if inside(x, y) {
                [255, 255, 255, 255]
            } else if [(1, 0), (-1, 0), (0, 1), (0, -1)].iter().any(|(dx, dy)| inside(x + dx, y + dy)) {
                [0, 0, 0, 255]
            } else {
                [0, 0, 0, 0]
            };
            pixels.extend_from_slice(&pixel);
        }
    }
    pixels
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let value = |flag: &str| args.iter().position(|a| a == flag).and_then(|i| args.get(i + 1)).cloned();
    let port: u16 = value("--port").map(|p| p.parse().expect("port")).unwrap_or(3390);
    let paste = args.iter().any(|a| a == "--paste");
    let copy_text = value("--copy-text");
    let pointers = args.iter().any(|a| a == "--pointers");
    let seconds = |flag: &str| value(flag).map(|s| Duration::from_secs(s.parse().expect("seconds")));
    let end_after = seconds("--end-after");
    let sign_out_after = seconds("--sign-out-after");

    // Bind the requested port by starting the server, then report it.
    let server = toolbox_core::rdp_test_server::start_on(
        format!("127.0.0.1:{port}").parse().expect("address"),
        toolbox_core::rdp_test_server::TestServerConfig {
            graphics_pipeline: args.iter().any(|a| a == "--graphics-pipeline"),
            ..Default::default()
        },
    )
    .await
    .expect("start rdp test server");
    eprintln!("rdp test server listening on {} (demo / secret)", server.addr);

    let mut announcements = 0;
    let mut texts = 0;
    let mut contents = 0;
    let mut copied = false;
    let mut next_stream = 1;
    let mut last_summary = String::new();
    let mut activations = 0;
    let mut moves = 0;
    let mut keys = 0;
    let mut zone = None;
    let mut arrows_sent = false;
    // When the session this server is to end by itself started.
    let mut started: Option<Instant> = None;
    loop {
        tokio::time::sleep(Duration::from_millis(250)).await;
        let mut observed = server.observed.lock().unwrap();

        // What the client announced since the last look.
        let announced = std::mem::take(&mut observed.clipboard_formats);
        // The file list asked for below, once it has arrived.
        let files = observed.clipboard_files.take();
        let new_texts: Vec<_> = observed.clipboard_text.iter().skip(texts).cloned().collect();
        texts = observed.clipboard_text.len();
        let new_contents: Vec<_> = observed.clipboard_file_contents.iter().skip(contents).cloned().collect();
        contents = observed.clipboard_file_contents.len();
        let clipboard_ready = observed.clipboard_ready;
        // A session started, or started over: the client keeps no pointer
        // shapes from before.
        let activated = observed.activations > activations;
        activations = observed.activations;
        let width = observed.layouts.last().map_or(640, |(width, _)| *width);
        let moved_to = observed.mouse.iter().skip(moves).rev().find_map(|event| match event {
            MouseEvent::Move { x, .. } | MouseEvent::Button { x, .. } => Some(u32::from(*x)),
            _ => None,
        });
        moves = observed.mouse.len();
        let new_keys: Vec<String> = observed
            .keys
            .iter()
            .skip(keys)
            .map(|event| {
                let name = |code: &u8, extended: &bool| format!("{}{code:02x}", if *extended { "e0 " } else { "" });
                match event {
                    KeyboardEvent::Pressed { code, extended } => format!("down {}", name(code, extended)),
                    KeyboardEvent::Released { code, extended } => format!("up {}", name(code, extended)),
                    KeyboardEvent::UnicodePressed(_) => "down (a character)".to_owned(),
                    KeyboardEvent::UnicodeReleased(_) => "up (a character)".to_owned(),
                    KeyboardEvent::Synchronize(_) => "lock keys".to_owned(),
                }
            })
            .collect();
        keys = observed.keys.len();
        let summary = format!(
            "keys={} mouse={} layouts={:?} graphics={:?} h264_frames={}",
            observed.keys.len(),
            observed.mouse.len(),
            observed.layouts,
            observed.graphics_capabilities,
            observed.h264_frames
        );
        drop(observed);

        for key in new_keys {
            eprintln!("key: {key}");
        }
        if summary != last_summary {
            eprintln!("{summary}");
            last_summary = summary;
        }
        // The shape goes out in full once per session; after that it is
        // named by its place in the client's cache, as a desktop does.
        let send_arrows = |in_full: bool| {
            if in_full {
                let middle = ARROWS_SIZE / 2;
                server.pointer_shape(ARROWS_CACHE_INDEX, ARROWS_SIZE, ARROWS_SIZE, (middle, middle), &two_arrows());
            } else {
                server.pointer_cached(ARROWS_CACHE_INDEX);
            }
            eprintln!("pointer: two arrows{}", if in_full { " (new shape)" } else { "" });
        };
        if activated {
            started = Some(Instant::now());
        }
        if let Some(running) = started.map(|at| at.elapsed()) {
            if sign_out_after.is_some_and(|limit| running >= limit) {
                started = None;
                server.sign_out();
                eprintln!("session: signed out on the remote side");
            } else if end_after.is_some_and(|limit| running >= limit) {
                started = None;
                server.end_idle_session();
                eprintln!("session: ended by the host (idle time limit)");
            }
        }
        if pointers && activated {
            send_arrows(true);
            arrows_sent = true;
            zone = Some(0);
        }
        if let (true, Some(x)) = (pointers, moved_to) {
            let now = (x * 3 / width.max(1)).min(2);
            if Some(now) != zone {
                zone = Some(now);
                match now {
                    0 => {
                        send_arrows(!arrows_sent);
                        arrows_sent = true;
                    }
                    1 => {
                        server.pointer_default();
                        eprintln!("pointer: standard arrow");
                    }
                    _ => {
                        server.pointer_hidden();
                        eprintln!("pointer: hidden");
                    }
                }
            }
        }
        for formats in announced {
            announcements += 1;
            let has_files = formats.iter().any(|(_, name)| name.as_deref() == Some("FileGroupDescriptorW"));
            let has_text = formats.iter().any(|(id, _)| *id == CF_UNICODETEXT);
            eprintln!("clipboard announcement {announcements}: text={has_text} files={has_files}");
            if paste && has_files {
                server.clipboard_paste_file_list();
            } else if paste && has_text {
                server.clipboard_paste_text();
            }
        }
        if let Some(files) = files {
            let total: u64 = files.iter().filter_map(|(_, size)| *size).sum();
            eprintln!("clipboard files: {} entries, {total} bytes", files.len());
            // Read the start of the first file, as a paste would.
            if let Some((index, size)) = files.iter().enumerate().find_map(|(i, (_, size))| size.map(|s| (i, s))) {
                let length = size.min(4096) as u32;
                if length > 0 {
                    server.clipboard_read_file(next_stream, index as i32, Some((0, length)));
                    next_stream += 1;
                }
            }
        }
        for text in new_texts {
            match text {
                Some(text) => eprintln!("clipboard text: {} characters", text.chars().count()),
                None => eprintln!("clipboard text: refused"),
            }
        }
        for (stream, data) in new_contents {
            match data {
                Some(data) => eprintln!("clipboard file read {stream}: {} bytes", data.len()),
                None => eprintln!("clipboard file read {stream}: refused"),
            }
        }
        if let (Some(text), true, false) = (&copy_text, clipboard_ready, copied) {
            copied = true;
            server.clipboard_copy_text(text);
            eprintln!("copied {} characters on the remote side", text.chars().count());
        }
    }
}
