//! Remote Desktop sessions over IronRDP.
//!
//! Each session runs on its own thread, so decoding a large frame never
//! holds up another session. The session owns the connection, the decoded
//! framebuffer and an IOSurface it copies changed pixels into; the app
//! shows that surface (see `rdp_surface.rs`). Graphics come over the
//! graphics pipeline (H.264 through VideoToolbox, RemoteFX Progressive,
//! ClearCodec) when the server has it, RemoteFX otherwise. Resizing goes
//! through the Display Control channel and falls back to reconnecting at
//! the new size when the server lacks it. The clipboard is shared over
//! CLIPRDR (see `rdp_clipboard.rs`; `ClipboardSync` here decides what is
//! announced and answered, and keeps a log of it for the app). What the
//! server makes of its pointer is passed to the app, which shows it as the
//! Mac's cursor (`RdpPointer`). The Mac's Command key is the remote's
//! Windows key, with exceptions the app names (`rdp_keys.rs`).

use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use ironrdp::cliprdr::pdu::{
    ClipboardFormat, ClipboardFormatId, FileContentsResponse, FileDescriptor, FormatDataResponse,
};
use ironrdp::cliprdr::CliprdrClient;
use ironrdp::connector::connection_activation::ConnectionActivationState;
use ironrdp::connector::{self, BitmapConfig, ClientConnector, ConnectionResult, Credentials, DesktopSize};
use ironrdp::core::WriteBuf;
use ironrdp::displaycontrol::client::DisplayControlClient;
use ironrdp::dvc::DrdynvcClient;
use ironrdp::graphics::image_processing::PixelFormat;
use ironrdp::graphics::pointer::DecodedPointer;
use ironrdp::input::{Database, MouseButton, MousePosition, Operation, Scancode, WheelRotations};
use ironrdp::pdu::gcc::{ConnectionType, KeyboardType, RdpVersion};
use ironrdp::pdu::geometry::InclusiveRectangle;
use ironrdp::pdu::input::fast_path::FastPathInputEvent;
use ironrdp::pdu::rdp::capability_sets::{
    client_codecs_capabilities, BitmapCodecs, CodecProperty, MajorPlatformType, RailSupportLevel,
};
use ironrdp::pdu::rdp::client_info::{CompressionType, PerformanceFlags, TimezoneInfo};
use ironrdp::pdu::PduResult;
use ironrdp::session::image::DecodedImage;
use ironrdp::pdu::rdp::server_error_info::{ErrorInfo, ProtocolIndependentCode};
use ironrdp::session::{ActiveStage, ActiveStageBuilder, ActiveStageOutput, GracefulDisconnectReason};
use ironrdp::svc::{SvcMessage, SvcProcessorMessages};
use ironrdp_egfx::client::{GraphicsPipelineClient, GraphicsPipelineHandler};
use ironrdp_egfx::decode::H264Decoder;
use ironrdp_tls::CertificateValidation;
use ironrdp_tokio::reqwest::ReqwestNetworkClient;
use ironrdp_tokio::{
    connect_begin, connect_finalize, mark_as_upgraded, single_sequence_step_read, split_tokio_framed, FramedWrite as _,
    TokioFramed,
};
use tokio::net::TcpStream;
use tokio::sync::mpsc;

use crate::error::{lock_or_recover, CoreError};
use crate::rdp_clipboard::{
    build_file_offer, read_file_contents, text_for_remote, BoundedCliprdr, ClipboardBackend, ClipboardEvent, FileOffer,
};
use crate::rdp_h264::VideoToolboxDecoder;
use crate::rdp_keys::{CommandKeys, KeyEvent};
use crate::rdp_surface::{copy_as_bgra, FrameSurface};

#[derive(Clone, uniffi::Record)]
pub struct RdpConfig {
    pub host: String,
    pub port: u16,
    pub username: String,
    pub password: String,
    pub domain: Option<String>,
    /// Initial desktop size in pixels.
    pub width: u16,
    pub height: u16,
    /// Desktop scale percentage (100–500); 0 leaves it to the server.
    pub scale_factor: u32,
    pub accept_invalid_certs: bool,
    pub connect_timeout_secs: u32,
    /// Offer the graphics pipeline and RemoteFX. Off leaves the server
    /// nothing but plain bitmap updates: slower, for a host that
    /// misbehaves with the newer codecs.
    pub fast_graphics: bool,
    /// Share the clipboard with the remote desktop.
    pub clipboard: bool,
}

impl std::fmt::Debug for RdpConfig {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RdpConfig")
            .field("host", &self.host)
            .field("port", &self.port)
            .field("username", &self.username)
            .field("password", &"<redacted>")
            .field("domain", &self.domain)
            .field("size", &(self.width, self.height))
            .field("scale_factor", &self.scale_factor)
            .field("accept_invalid_certs", &self.accept_invalid_certs)
            .field("fast_graphics", &self.fast_graphics)
            .field("clipboard", &self.clipboard)
            .finish()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RdpMouseButton {
    Left,
    Middle,
    Right,
    X1,
    X2,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FrameSize {
    pub width: u16,
    pub height: u16,
}

/// Smallest and largest desktop edge Display Control accepts (MS-RDPEDISP).
const MIN_DESKTOP_EDGE: u32 = 200;
const MAX_DESKTOP_EDGE: u32 = 8192;

/// The desktop size to request for a wanted size in pixels. Each edge is
/// kept within what Display Control accepts, the height is made even, and
/// the width is rounded down to a multiple of 4: RDP bitmap rows are padded
/// to 4-pixel boundaries and some servers drop the connection when asked
/// for anything else. Sessions apply this themselves; the app calls it to
/// know which size it will get.
#[uniffi::export]
pub fn rdp_desktop_size(width: u32, height: u32) -> FrameSize {
    let width = width.clamp(MIN_DESKTOP_EDGE, MAX_DESKTOP_EDGE) & !3;
    let height = height.clamp(MIN_DESKTOP_EDGE, MAX_DESKTOP_EDGE) & !1;
    FrameSize {
        width: width as u16,
        height: height as u16,
    }
}

/// How the remote desktop wants the pointer to look. It sends this apart
/// from the picture, so the app shows it as the Mac's own cursor.
#[derive(Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RdpPointer {
    /// The standard arrow.
    Default,
    /// No pointer at all.
    Hidden,
    /// A picture of `width` by `height` pixels: RGBA rows, top row first,
    /// alpha not premultiplied. The hot spot is the pixel that points.
    Shape {
        width: u16,
        height: u16,
        hotspot_x: u16,
        hotspot_y: u16,
        rgba: Vec<u8>,
    },
}

impl std::fmt::Debug for RdpPointer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Default => f.write_str("Default"),
            Self::Hidden => f.write_str("Hidden"),
            Self::Shape { width, height, hotspot_x, hotspot_y, rgba } => {
                write!(f, "Shape {width}x{height} hot spot ({hotspot_x}, {hotspot_y}), {} bytes", rgba.len())?;
                // The pixels of a small shape, which is what a test compares.
                if rgba.len() <= 64 {
                    write!(f, " {rgba:02x?}")?;
                }
                Ok(())
            }
        }
    }
}

/// Implemented on the Swift side; invoked from the session's thread.
#[uniffi::export(callback_interface)]
pub trait RdpListener: Send + Sync {
    /// The session is up. `surface_id` names the IOSurface that holds the
    /// desktop (`IOSurfaceLookup`); it is `width` by `height` BGRA pixels.
    fn on_connected(&self, width: u16, height: u16, surface_id: u32);
    /// The desktop has a new size and a new surface. The surface starts
    /// black; `on_region_updated` follows when it has been painted.
    fn on_desktop_resized(&self, width: u16, height: u16, surface_id: u32);
    /// Pixels of the current surface changed.
    fn on_region_updated(&self, x: u16, y: u16, width: u16, height: u16);
    /// The remote desktop changed what the pointer looks like, as it does
    /// when the pointer reaches the edge of a window or a text field.
    fn on_pointer_changed(&self, pointer: RdpPointer);
    fn on_error(&self, message: String);
    /// The session is over. `clean` is true when that was meant: its user
    /// signed out on the host, or it was closed here. It is false when the
    /// host ended the session for a reason of its own (`reason` is then a
    /// sentence saying so, and no `on_error` came before) and after a
    /// failure (`on_error` came before, with what went wrong).
    fn on_closed(&self, reason: String, clean: bool);
    /// The clipboard channel is open: `clipboard_offer` now reaches the
    /// remote desktop.
    fn on_clipboard_ready(&self);
    /// Something was copied on the remote desktop. `clipboard_fetch_text`
    /// brings its text over.
    fn on_clipboard_remote_changed(&self, has_text: bool);
    /// The text asked for with `clipboard_fetch_text`.
    fn on_clipboard_text(&self, text: String);
    /// The remote desktop is pasting the text that was offered; answer with
    /// `clipboard_provide_text`.
    fn on_clipboard_text_requested(&self);
    /// Something worth telling the user that is not an error.
    fn on_notice(&self, message: String);
    /// A line for the clipboard's log: what was announced, asked for,
    /// handed over or refused, in the order it happened. Never text from a
    /// clipboard, the name of a file or the size of anything.
    fn on_clipboard_trace(&self, line: String);
}

enum Cmd {
    Operations(Vec<Operation>),
    Resize { width: u16, height: u16, scale_factor: u32 },
    ClipboardOffer { has_text: bool, files: Vec<String> },
    ClipboardText(Option<String>),
    ClipboardFetchText,
    ReleaseKeys,
    Close,
}

/// What the session shares with the object the app holds.
struct Shared {
    image: Mutex<Option<DecodedImage>>,
    closed: AtomicBool,
}

#[derive(uniffi::Object)]
pub struct RdpSession {
    tx: mpsc::UnboundedSender<Cmd>,
    shared: Arc<Shared>,
    /// What the Mac's Command key has come to on the remote desktop.
    command: Mutex<CommandKeys>,
}

#[uniffi::export]
impl RdpSession {
    /// Starts connecting immediately and returns. Progress arrives on `listener`.
    #[uniffi::constructor]
    pub fn connect(mut config: RdpConfig, listener: Box<dyn RdpListener>) -> Arc<Self> {
        let size = rdp_desktop_size(config.width.into(), config.height.into());
        config.width = size.width;
        config.height = size.height;
        let (tx, rx) = mpsc::unbounded_channel();
        let shared = Arc::new(Shared {
            image: Mutex::new(None),
            closed: AtomicBool::new(false),
        });
        let listener: Arc<dyn RdpListener> = Arc::from(listener);

        let (thread_shared, thread_listener) = (shared.clone(), listener.clone());
        let spawned = std::thread::Builder::new().name("toolbox-rdp".into()).spawn(move || {
            match tokio::runtime::Builder::new_current_thread().enable_all().build() {
                Ok(runtime) => runtime.block_on(run_session(config, &thread_listener, rx, &thread_shared)),
                Err(e) => {
                    thread_listener.on_error(format!("could not start the session: {e}"));
                    thread_listener.on_closed("connection failed".into(), false);
                }
            }
            thread_shared.closed.store(true, Ordering::SeqCst);
        });
        if let Err(e) = spawned {
            listener.on_error(format!("could not start the session: {e}"));
            listener.on_closed("connection failed".into(), false);
            shared.closed.store(true, Ordering::SeqCst);
        }
        Arc::new(Self {
            tx,
            shared,
            command: Mutex::new(CommandKeys::default()),
        })
    }

    pub fn frame_size(&self) -> FrameSize {
        match lock_or_recover(&self.shared.image).as_ref() {
            Some(img) => FrameSize { width: img.width(), height: img.height() },
            None => FrameSize { width: 0, height: 0 },
        }
    }

    /// Pixels of a rectangle as tightly packed BGRA rows, clipped to the
    /// frame. The app displays the surface instead; this is for tests and
    /// for taking a picture of the desktop.
    pub fn copy_region(&self, x: u16, y: u16, width: u16, height: u16) -> Vec<u8> {
        let guard = lock_or_recover(&self.shared.image);
        let Some(img) = guard.as_ref() else {
            return Vec::new();
        };
        let (frame_w, frame_h) = (usize::from(img.width()), usize::from(img.height()));
        let (x, y) = (usize::from(x), usize::from(y));
        if x >= frame_w || y >= frame_h {
            return Vec::new();
        }
        let w = usize::from(width).min(frame_w - x);
        let h = usize::from(height).min(frame_h - y);
        let stride = img.stride();
        let data = img.data();
        let mut out = vec![0u8; w * h * 4];
        for (row, to) in out.chunks_exact_mut(w * 4).enumerate() {
            let start = (y + row) * stride + x * 4;
            copy_as_bgra(img.pixel_format(), &data[start..start + w * 4], to);
        }
        out
    }

    pub fn mouse_move(&self, x: u16, y: u16) {
        self.send(vec![Operation::MouseMove(MousePosition { x, y })]);
    }

    pub fn mouse_button(&self, button: RdpMouseButton, pressed: bool) {
        let button = match button {
            RdpMouseButton::Left => MouseButton::Left,
            RdpMouseButton::Middle => MouseButton::Middle,
            RdpMouseButton::Right => MouseButton::Right,
            RdpMouseButton::X1 => MouseButton::X1,
            RdpMouseButton::X2 => MouseButton::X2,
        };
        if pressed {
            self.send_after_command(CommandKeys::before_press, [Operation::MouseButtonPressed(button)]);
        } else {
            self.send(vec![Operation::MouseButtonReleased(button)]);
        }
    }

    /// Wheel movement; 120 units is one notch.
    pub fn scroll(&self, vertical: bool, units: i16) {
        self.send(vec![Operation::WheelRotations(WheelRotations {
            is_vertical: vertical,
            rotation_units: units,
        })]);
    }

    /// A PC/AT set 1 scancode, `extended` for the E0-prefixed keys.
    pub fn key(&self, scancode: u8, extended: bool, pressed: bool) {
        let code = Scancode::from_u8(extended, scancode);
        if pressed {
            self.send_after_command(CommandKeys::before_press, [Operation::KeyPressed(code)]);
        } else {
            self.send(vec![Operation::KeyReleased(code)]);
        }
    }

    /// Text input for keys without a scancode.
    pub fn unicode(&self, code_point: u32, pressed: bool) {
        let Some(ch) = char::from_u32(code_point) else {
            return;
        };
        if pressed {
            self.send_after_command(CommandKeys::before_press, [Operation::UnicodeKeyPressed(ch)]);
        } else {
            self.send(vec![Operation::UnicodeKeyReleased(ch)]);
        }
    }

    /// One of the Mac's Command keys went down or up. It is the remote
    /// desktop's Windows key, but the remote hears of it only once it is
    /// known what it was pressed for: with another key or a click it is the
    /// Windows key held, alone it is a tap of that key (the Start menu), and
    /// for `control_shortcut` and `command_key_used` it is nothing at all.
    pub fn command_key(&self, right: bool, pressed: bool) {
        self.send_after_command(|command| command.changed(right, pressed), []);
    }

    /// Command with this key, sent to the remote desktop as Control with it:
    /// ⌘V arrives as Ctrl+V. The whole stroke, down and up.
    pub fn control_shortcut(&self, scancode: u8, extended: bool) {
        self.send_after_command(|command| command.with_control(scancode, extended), []);
    }

    /// The app kept the shortcut Command was pressed for (⌘W closes the
    /// pane): the remote desktop is not to see a tap of its Windows key.
    pub fn command_key_used(&self) {
        lock_or_recover(&self.command).kept_by_the_mac();
    }

    /// The pane lost the keyboard: every key and button the remote desktop
    /// holds down is let go, since their releases will not be seen here.
    pub fn release_keys(&self) {
        let mut command = lock_or_recover(&self.command);
        command.reset();
        let _ = self.tx.send(Cmd::ReleaseKeys);
    }

    /// Asks the server for a new desktop size (adjusted by `rdp_desktop_size`).
    pub fn resize(&self, width: u16, height: u16, scale_factor: u32) {
        let size = rdp_desktop_size(width.into(), height.into());
        let _ = self.tx.send(Cmd::Resize {
            width: size.width,
            height: size.height,
            scale_factor,
        });
    }

    /// Tells the remote desktop what this Mac's clipboard holds: text,
    /// and/or the files and folders at `files` (absolute paths), which take
    /// precedence. Nothing is sent but the announcement, and for files
    /// their names and sizes; contents follow only when the remote pastes.
    /// Call with `false` and no files when the clipboard has nothing to
    /// share, which also withdraws an earlier offer.
    pub fn clipboard_offer(&self, has_text: bool, files: Vec<String>) {
        let _ = self.tx.send(Cmd::ClipboardOffer { has_text, files });
    }

    /// Answers `on_clipboard_text_requested`; `None` when the text is no
    /// longer there to give.
    pub fn clipboard_provide_text(&self, text: Option<String>) {
        let _ = self.tx.send(Cmd::ClipboardText(text));
    }

    /// Asks the remote desktop for the text on its clipboard; it arrives
    /// through `on_clipboard_text`.
    pub fn clipboard_fetch_text(&self) {
        let _ = self.tx.send(Cmd::ClipboardFetchText);
    }

    pub fn close(&self) {
        let _ = self.tx.send(Cmd::Close);
    }

    pub fn is_closed(&self) -> bool {
        self.shared.closed.load(Ordering::SeqCst)
    }
}

impl RdpSession {
    fn send(&self, ops: Vec<Operation>) {
        let _ = self.tx.send(Cmd::Operations(ops));
    }

    /// Sends what `change` makes of the Command key, then `then`, as one
    /// batch: a Windows key that is due goes down before the key it is
    /// held with.
    fn send_after_command(
        &self,
        change: impl FnOnce(&mut CommandKeys) -> Vec<KeyEvent>,
        then: impl IntoIterator<Item = Operation>,
    ) {
        let mut command = lock_or_recover(&self.command);
        let mut ops: Vec<Operation> = change(&mut command)
            .into_iter()
            .map(|key| {
                let code = Scancode::from_u8(key.extended, key.code);
                if key.pressed {
                    Operation::KeyPressed(code)
                } else {
                    Operation::KeyReleased(code)
                }
            })
            .collect();
        ops.extend(then);
        if !ops.is_empty() {
            self.send(ops);
        }
    }
}

enum Flow {
    /// The session is over. `clean` as in [`RdpListener::on_closed`].
    Closed { reason: String, clean: bool },
    Reconnect { width: u16, height: u16, scale_factor: u32 },
}

/// What the app is told about a session the host ended in good order.
///
/// Only the user signing out is an end that was meant: nothing is left to
/// come back to. Everything else a host ends a session for (a time limit,
/// another connection taking the session, an administrator, a restart) is
/// its own doing, and the app keeps the pane with the reason in it so the
/// session can be connected again.
fn ended_by_host(reason: &GracefulDisconnectReason) -> Flow {
    // The host names its reason with a code, which IronRDP hands on as
    // that code's description only.
    let description = |code| ErrorInfo::ProtocolIndependentCode(code).description();
    let why = match reason {
        // All an older host says about a sign-out.
        GracefulDisconnectReason::UserInitiated => None,
        GracefulDisconnectReason::Other(why) if *why == description(ProtocolIndependentCode::LogoffByUser) => None,
        GracefulDisconnectReason::ServerInitiated => Some(String::new()),
        GracefulDisconnectReason::Other(why) => {
            // Without the kind of code IronRDP puts in front, in brackets.
            let why = why.strip_prefix('[').and_then(|rest| rest.split_once("] ")).map_or(why.as_str(), |(_, why)| why);
            Some(format!(" {why}."))
        }
    };
    match why {
        None => Flow::Closed {
            reason: "signed out".into(),
            clean: true,
        },
        Some(why) => Flow::Closed {
            reason: format!("The host ended the session.{why}"),
            clean: false,
        },
    }
}

/// The surface the app displays, kept the size of the decoded image.
struct Presenter<'a> {
    listener: &'a Arc<dyn RdpListener>,
    surface: Option<FrameSurface>,
    connected: bool,
}

/// A listener call to make once the image lock is released.
enum Notice {
    Resized { width: u16, height: u16, surface_id: u32 },
    Region(InclusiveRectangle),
}

impl Presenter<'_> {
    /// Gives the image a surface of its size if it has none, then copies
    /// `regions` into it. Returns what to tell the app.
    fn present(&mut self, image: &DecodedImage, regions: &[InclusiveRectangle]) -> Result<Vec<Notice>, CoreError> {
        let mut notices = Vec::new();
        let size = (usize::from(image.width()), usize::from(image.height()));
        if self.surface.as_ref().map(FrameSurface::size) != Some(size) {
            let surface = FrameSurface::new(image.width(), image.height())
                .ok_or_else(|| CoreError::Connect("could not allocate a surface for the desktop".into()))?;
            notices.push(Notice::Resized {
                width: image.width(),
                height: image.height(),
                surface_id: surface.id(),
            });
            self.surface = Some(surface);
        }
        if let Some(surface) = &self.surface {
            surface.write(image, regions);
        }
        notices.extend(regions.iter().cloned().map(Notice::Region));
        Ok(notices)
    }

    fn deliver(&mut self, notices: Vec<Notice>) {
        for notice in notices {
            match notice {
                Notice::Resized { width, height, surface_id } if self.connected => {
                    self.listener.on_desktop_resized(width, height, surface_id);
                }
                Notice::Resized { width, height, surface_id } => {
                    self.connected = true;
                    self.listener.on_connected(width, height, surface_id);
                }
                Notice::Region(region) => {
                    let width = region.right.saturating_sub(region.left).saturating_add(1);
                    let height = region.bottom.saturating_sub(region.top).saturating_add(1);
                    self.listener.on_region_updated(region.left, region.top, width, height);
                }
            }
        }
    }
}

async fn run_session(
    config: RdpConfig,
    listener: &Arc<dyn RdpListener>,
    mut rx: mpsc::UnboundedReceiver<Cmd>,
    shared: &Shared,
) {
    let mut size = (config.width, config.height);
    let mut scale = config.scale_factor;
    let mut presenter = Presenter {
        listener,
        surface: None,
        connected: false,
    };
    loop {
        match connect(&config, size, scale).await {
            Err(e) => {
                listener.on_error(e.to_string());
                listener.on_closed("connection failed".into(), false);
                break;
            }
            Ok(connection) => {
                let desktop = connection.result.desktop_size;
                let image = DecodedImage::new(PixelFormat::BgrA32, desktop.width, desktop.height);
                let presented = presenter.present(&image, &[]);
                *lock_or_recover(&shared.image) = Some(image);
                let outcome = match presented {
                    Ok(notices) => {
                        presenter.deliver(notices);
                        active_session(connection, &mut presenter, &mut rx, shared).await
                    }
                    Err(e) => Err(e),
                };
                match outcome {
                    Ok(Flow::Closed { reason, clean }) => {
                        listener.on_closed(reason, clean);
                        break;
                    }
                    Ok(Flow::Reconnect { width, height, scale_factor }) => {
                        log::info!("display control unavailable; reconnecting at {width}x{height}");
                        size = (width, height);
                        scale = scale_factor;
                    }
                    Err(e) => {
                        listener.on_error(e.to_string());
                        listener.on_closed("connection lost".into(), false);
                        break;
                    }
                }
            }
        }
    }
}

/// An established connection, ready for the active stage.
struct Connection {
    result: ConnectionResult,
    framed: TokioFramed<ironrdp_tls::TlsStream<TcpStream>>,
    /// Events from the clipboard channel; `None` when it is not shared.
    clipboard: Option<mpsc::UnboundedReceiver<ClipboardEvent>>,
}

/// The graphics pipeline keeps the pixels itself and the session draws
/// them into the framebuffer, so its notifications are not needed.
struct GraphicsEvents;
impl GraphicsPipelineHandler for GraphicsEvents {}

fn h264_decoder() -> Option<Box<dyn H264Decoder>> {
    Some(Box::new(VideoToolboxDecoder::new()))
}

async fn connect(config: &RdpConfig, size: (u16, u16), scale: u32) -> Result<Connection, CoreError> {
    if config.host.trim().is_empty() {
        return Err(CoreError::Invalid("host is required".into()));
    }
    let addr = format!("{}:{}", config.host.trim(), config.port);
    let timeout = Duration::from_secs(u64::from(config.connect_timeout_secs.max(1)));
    let tcp = tokio::time::timeout(timeout, TcpStream::connect(&addr))
        .await
        .map_err(|_| CoreError::Connect(format!("timed out connecting to {addr}")))?
        .map_err(|e| CoreError::Connect(format!("{addr}: {e}")))?;
    let _ = tcp.set_nodelay(true);
    let client_addr = tcp.local_addr().map_err(|e| CoreError::Connect(e.to_string()))?;

    let mut dynamic_channels = DrdynvcClient::new().with_dynamic_channel(DisplayControlClient::new(|_| Ok(Vec::new())));
    if config.fast_graphics {
        // One decoder serves the desktop; a server that encodes further
        // surfaces as streams of their own gets one for each.
        dynamic_channels = dynamic_channels.with_dynamic_channel(
            GraphicsPipelineClient::new(Box::new(GraphicsEvents), h264_decoder())
                .with_h264_decoder_factory(Box::new(h264_decoder)),
        );
    }
    let mut framed = TokioFramed::new(tcp);
    let mut connector =
        ClientConnector::new(build_config(config, size, scale), client_addr).with_static_channel(dynamic_channels);
    let clipboard = config.clipboard.then(|| {
        let (events, receiver) = mpsc::unbounded_channel();
        connector.attach_static_channel(BoundedCliprdr::new(ClipboardBackend::new(events)));
        receiver
    });

    let should_upgrade = connect_begin(&mut framed, &mut connector)
        .await
        .map_err(|e| CoreError::Connect(format!("RDP negotiation with {addr} failed: {e}")))?;

    let initial = framed.into_inner_no_leftover();
    let validation = if config.accept_invalid_certs {
        CertificateValidation::DangerouslyAcceptInvalidCertificate
    } else {
        CertificateValidation::Strict
    };
    let (tls, certificate) = ironrdp_tls::upgrade_with_certificate_validation(initial, config.host.trim(), validation)
        .await
        .map_err(|e| CoreError::Connect(format!("TLS to {addr} failed: {e}")))?;
    let public_key = ironrdp_tls::extract_tls_server_public_key(&certificate)
        .ok_or_else(|| CoreError::Connect("server certificate has no usable public key".into()))?
        .to_vec();
    let upgraded = mark_as_upgraded(should_upgrade, &mut connector);

    let mut framed = TokioFramed::new(tls);
    let mut network = ReqwestNetworkClient::new();
    let outcome = connect_finalize(
        upgraded,
        connector,
        &mut framed,
        &mut network,
        config.host.trim().to_owned().into(),
        public_key,
        None,
    )
    .await
    .map_err(|e| {
        let text = e.to_string();
        if text.contains("CredSSP") || text.contains("credential") || text.contains("logon") {
            CoreError::Auth(format!("RDP logon to {addr} failed: {text}"))
        } else {
            CoreError::Connect(format!("RDP connection to {addr} failed: {text}"))
        }
    })?;
    let result = outcome
        .into_connected()
        .map_err(|e| CoreError::Connect(format!("RDP connection to {addr} was redirected: {e}")))?;
    Ok(Connection { result, framed, clipboard })
}

/// The bitmap codecs to advertise: RemoteFX and nothing else. IronRDP's
/// list grows with the features other crates in the build switch on (the
/// test server brings QOI), and a codec named here is one the server may
/// send, so it is cut back to what this session is built to decode.
fn remotefx_only() -> BitmapCodecs {
    let mut codecs = client_codecs_capabilities(&[]).unwrap_or_default();
    codecs.0.retain(|codec| matches!(codec.property, CodecProperty::RemoteFx(_)));
    codecs
}

fn build_config(config: &RdpConfig, size: (u16, u16), scale: u32) -> connector::Config {
    connector::Config {
        credentials: Credentials::UsernamePassword {
            username: config.username.clone(),
            password: config.password.clone(),
        },
        domain: config.domain.clone().filter(|d| !d.trim().is_empty()),
        enable_tls: true,
        enable_credssp: true,
        enable_standard_rdp_security: false,
        keyboard_type: KeyboardType::IBM_ENHANCED,
        keyboard_subtype: 0,
        keyboard_layout: 0,
        keyboard_functional_keys_count: 12,
        connection_type: ConnectionType::Lan,
        ime_file_name: String::new(),
        dig_product_id: String::new(),
        desktop_size: DesktopSize { width: size.0, height: size.1 },
        monitor_layout: None,
        // RemoteFX for servers without the graphics pipeline. Without any
        // codec the server is left with plain bitmap updates.
        bitmap: config.fast_graphics.then(|| BitmapConfig {
            lossy_compression: true,
            color_depth: 32,
            codecs: remotefx_only(),
        }),
        client_build: 0,
        client_name: "Toolbox".to_owned(),
        client_dir: "C:\\Windows\\System32\\mstscax.dll".to_owned(),
        platform: MajorPlatformType::MACINTOSH,
        // The server says what the pointer looks like and the app shows
        // that as the Mac's cursor (`RdpPointer`). Nothing is drawn into
        // the frame: the cursor moves with the hand, not with the network.
        enable_server_pointer: true,
        request_data: None,
        autologon: false,
        enable_audio_playback: false,
        enable_audio_capture: false,
        compression_type: Some(CompressionType::Rdp61),
        pointer_software_rendering: false,
        multitransport_flags: None,
        support_dyn_vc_gfx_protocol: config.fast_graphics,
        rdp_version: RdpVersion::V5_PLUS,
        performance_flags: PerformanceFlags::default(),
        desktop_scale_factor: if (100..=500).contains(&scale) { scale } else { 0 },
        desktop_physical_size: None,
        desktop_orientation: None,
        device_scale_factor: None,
        monitor_extended_layout: None,
        relative_mouse_input: false,
        hardware_id: None,
        license_cache: None,
        timezone_info: TimezoneInfo::default(),
        alternate_shell: String::new(),
        work_dir: String::new(),
        remote_application_mode: false,
        rail_support_level: RailSupportLevel::empty(),
    }
}

/// The pointer's look after a batch of session outputs, when it changed.
/// A shape the server sent before arrives as "hidden" and then the shape,
/// so only the last word counts.
fn pointer_change(outputs: &[ActiveStageOutput]) -> Option<RdpPointer> {
    outputs.iter().rev().find_map(|output| match output {
        ActiveStageOutput::PointerDefault => Some(RdpPointer::Default),
        ActiveStageOutput::PointerHidden => Some(RdpPointer::Hidden),
        ActiveStageOutput::PointerBitmap(pointer) => Some(pointer_shape(pointer)),
        _ => None,
    })
}

/// The largest pointer, in pixels a side, that this client tells a server
/// it takes (the Large Pointer capability).
const MAX_POINTER_EDGE: u16 = 384;

/// A decoded pointer as the app is told of it. The numbers come from the
/// server: a shape larger than a server may send, or one whose pixels do
/// not match its size, is not passed on (the standard arrow shows instead).
fn pointer_shape(pointer: &DecodedPointer) -> RdpPointer {
    let (width, height) = (pointer.width, pointer.height);
    if width == 0 || height == 0 {
        return RdpPointer::Hidden; // a shape of no size is one way to hide it
    }
    let bytes = usize::from(width) * usize::from(height) * 4;
    if width > MAX_POINTER_EDGE || height > MAX_POINTER_EDGE || pointer.bitmap_data.len() != bytes {
        log::warn!("ignoring a {width}x{height} pointer of {} bytes", pointer.bitmap_data.len());
        return RdpPointer::Default;
    }
    RdpPointer::Shape {
        width,
        height,
        hotspot_x: pointer.hotspot_x.min(width - 1),
        hotspot_y: pointer.hotspot_y.min(height - 1),
        rgba: pointer.bitmap_data.clone(),
    }
}

/// How long to wait for Display Control capabilities before giving up on an
/// in-band resize and reconnecting instead.
const DISPLAY_CONTROL_WAIT: Duration = Duration::from_secs(3);
/// How long the app has to hand over clipboard text the remote asked for.
const CLIPBOARD_TEXT_WAIT: Duration = Duration::from_secs(5);
/// Most text requests waiting on the app at once; further ones are refused.
const MAX_TEXT_REQUESTS: usize = 8;
/// Most file ranges read for the remote at once; further requests are
/// refused until some finish.
const MAX_FILE_READS: usize = 8;
/// Most clipboard snapshots the remote may hold locked.
const MAX_CLIPBOARD_LOCKS: usize = 100;
/// How long a locked snapshot of files that have since left the clipboard
/// stays readable without being read: long enough for a paste in progress,
/// not a standing grant.
const CLIPBOARD_LOCK_IDLE: Duration = Duration::from_secs(60);

/// How often the remote may refuse the announcement of one clipboard and
/// still be told again.
const MAX_REFUSED_OFFERS: u32 = 5;

/// The files of a clipboard offer by list position; `None` marks a folder.
type OfferedFiles = Arc<Vec<Option<PathBuf>>>;

/// Results of work done off the session's thread.
enum Work {
    FileOffer { generation: u64, has_text: bool, offer: FileOffer },
    FileContents(FileContentsResponse<'static>),
}

/// What this side last announced as its clipboard, so that it can be said
/// again.
#[derive(Default)]
enum Announced {
    #[default]
    Nothing,
    Text,
    Files(Vec<FileDescriptor>),
}

/// How long to wait before announcing again once the remote has refused
/// the list `refusals` times in a row; `None` when that was once too often.
/// The channel's first list is repeated for as long as the session lasts,
/// more and more slowly: until the remote takes one there is no clipboard
/// at all.
fn announce_again_after(refusals: u32, channel_open: bool) -> Option<Duration> {
    match refusals {
        0 => None,
        1..=MAX_REFUSED_OFFERS => Some(Duration::from_secs(1 << (refusals - 1))),
        _ if channel_open => None,
        _ => Some(Duration::from_secs(30)),
    }
}

/// Which side's clipboard is shared, and what the remote may ask for.
#[derive(Default)]
struct ClipboardSync {
    /// The channel finished its handshake.
    ready: bool,
    /// An offer made before that.
    waiting_offer: Option<(bool, Vec<String>)>,
    /// Counts offers and remote copies, so a file list still being built
    /// for an older clipboard is dropped.
    generation: u64,
    /// What the remote was last told this side's clipboard holds.
    announced: Announced,
    /// How often in a row the remote refused that, and when to say it again.
    refusals: u32,
    announce_at: Option<Instant>,
    /// The remote may ask for the text this side offered.
    text_offered: bool,
    /// The files this side offered and still owns.
    files: Option<OfferedFiles>,
    /// The remote has begun to read them (noted in the log once).
    files_read: bool,
    /// Offers the remote locked, with the time each was last read: a paste
    /// in progress keeps reading its files after the clipboard has moved on.
    locked: HashMap<u32, (OfferedFiles, Instant)>,
    /// Text requests passed to the app, by the time each must be answered.
    text_requests: VecDeque<Instant>,
    /// Text requests sent to the remote and not yet answered.
    fetches: u32,
    file_reads: usize,
    /// Lines for the clipboard's log (`RdpListener::on_clipboard_trace`),
    /// until the session loop passes them on. What happened, in order;
    /// never what was on a clipboard.
    trace: Vec<String>,
}

/// Lets `act` use the clipboard channel and encodes what it wants sent.
/// Without the channel (not shared, or a server that has none) nothing
/// happens.
fn on_clipboard_channel(
    stage: &mut ActiveStage,
    sync: &mut ClipboardSync,
    act: impl FnOnce(&mut ClipboardSync, &mut CliprdrClient) -> Vec<SvcMessage>,
) -> Vec<u8> {
    let Some(channel) = stage.get_svc_processor_mut::<BoundedCliprdr>() else {
        return Vec::new();
    };
    let messages = act(sync, &mut channel.0);
    if messages.is_empty() {
        return Vec::new();
    }
    match stage.process_svc_processor_messages::<BoundedCliprdr>(messages.into()) {
        Ok(frame) => frame,
        Err(e) => {
            sync.note(format!("failed: could not be sent: {e}"));
            Vec::new()
        }
    }
}

impl ClipboardSync {
    fn note(&mut self, line: impl Into<String>) {
        self.trace.push(line.into());
    }

    /// What the channel wants sent for a call on it. A failure is noted and
    /// costs the clipboard operation, never the session.
    fn sent(&mut self, what: &str, result: PduResult<SvcProcessorMessages<CliprdrClient>>) -> Vec<SvcMessage> {
        match result {
            Ok(messages) => messages.into(),
            Err(e) => {
                self.note(format!("failed: {what}: {e}"));
                Vec::new()
            }
        }
    }

    /// Takes what this side's clipboard holds. Returns what to send.
    fn offer(
        &mut self,
        channel: &mut CliprdrClient,
        has_text: bool,
        files: Vec<String>,
        work: &mpsc::UnboundedSender<Work>,
    ) -> Vec<SvcMessage> {
        let what = match (files.len(), has_text) {
            (0, false) => "nothing".to_owned(),
            (0, true) => "text".to_owned(),
            (1, _) => "1 file or folder".to_owned(),
            (count, _) => format!("{count} files or folders"),
        };
        if !self.ready {
            self.note(format!("offer: {what}, kept until the channel is open"));
            self.waiting_offer = Some((has_text, files));
            return Vec::new();
        }
        self.note(format!("offer: {what}"));
        self.generation += 1;
        if files.is_empty() {
            return self.announce(channel, if has_text { Announced::Text } else { Announced::Nothing });
        }
        // Walking a copied folder touches the disk; the earlier offer stays
        // in force until the list is ready.
        let generation = self.generation;
        let work = work.clone();
        tokio::task::spawn_blocking(move || {
            let offer = build_file_offer(&files);
            let _ = work.send(Work::FileOffer { generation, has_text, offer });
        });
        Vec::new()
    }

    /// Announces `what` as this side's clipboard. It is new, so refusals of
    /// what was announced before no longer count.
    fn announce(&mut self, channel: &mut CliprdrClient, what: Announced) -> Vec<SvcMessage> {
        self.announced = what;
        self.refusals = 0;
        self.announce_at = None;
        self.send_announcement(channel)
    }

    /// Sends the list for what is announced, for the first time or again.
    fn send_announcement(&mut self, channel: &mut CliprdrClient) -> Vec<SvcMessage> {
        const TEXT: [ClipboardFormat; 1] = [ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)];
        self.files_read = false;
        match &self.announced {
            Announced::Nothing => {
                self.files = None;
                self.text_offered = false;
                let list = channel.initiate_copy(&[]);
                self.note("announced: nothing");
                self.sent("announcing nothing", list)
            }
            Announced::Text => {
                self.files = None;
                self.text_offered = true;
                let list = channel.initiate_copy(&TEXT);
                self.note("announced: text");
                self.sent("announcing text", list)
            }
            Announced::Files(descriptors) => {
                let count = descriptors.len();
                let list = channel.initiate_file_copy(descriptors.clone());
                self.note(format!("announced: {count} files and folders"));
                self.sent("announcing files", list)
            }
        }
    }

    /// The moment to repeat an announcement the remote refused has come.
    fn announce_again(&mut self, channel: &mut CliprdrClient) -> Vec<SvcMessage> {
        self.announce_at = None;
        self.note("announcing again");
        self.send_announcement(channel)
    }

    /// The remote took or refused the list this side last sent. A refusal
    /// is not final: the remote could not take the list at that moment (its
    /// clipboard was busy, its desktop not yet there), and since nothing
    /// changed on this side, nothing else would announce it again.
    fn list_answered(&mut self, accepted: bool, listener: &Arc<dyn RdpListener>) {
        if accepted {
            self.refusals = 0;
            self.announce_at = None;
            self.note("remote: took the list");
            return;
        }
        self.refusals += 1;
        let refusals = self.refusals;
        match announce_again_after(refusals, self.ready) {
            Some(wait) => {
                self.announce_at = Some(Instant::now() + wait);
                self.note(format!(
                    "remote: refused the list ({refusals} in a row); announcing again in {} s",
                    wait.as_secs()
                ));
            }
            None => {
                self.announce_at = None;
                self.note(format!("remote: refused the list ({refusals} in a row); not announcing it again"));
                if !matches!(self.announced, Announced::Nothing) {
                    listener.on_notice(
                        "The remote desktop is not taking this Mac's clipboard. Copy again to offer it once more."
                            .into(),
                    );
                }
            }
        }
    }

    fn offer_files(
        &mut self,
        channel: &mut CliprdrClient,
        listener: &Arc<dyn RdpListener>,
        generation: u64,
        has_text: bool,
        offer: FileOffer,
    ) -> Vec<SvcMessage> {
        if generation != self.generation {
            return Vec::new(); // the clipboard has moved on
        }
        let FileOffer { descriptors, sources, skipped } = offer;
        if skipped > 0 {
            let items = if skipped == 1 { "1 item".to_owned() } else { format!("{skipped} items") };
            listener.on_notice(format!(
                "{items} on the clipboard cannot be pasted on the remote desktop (unreadable, a link inside a folder, \
                 a name too long, or more than {} items).",
                crate::rdp_clipboard::MAX_OFFERED_FILES
            ));
        }
        let text = if has_text { Announced::Text } else { Announced::Nothing };
        if descriptors.is_empty() {
            return self.announce(channel, text);
        }
        match channel.initiate_file_copy(descriptors.clone()) {
            Ok(messages) => {
                self.note(format!("announced: {} files and folders", descriptors.len()));
                self.files = Some(Arc::new(sources));
                self.files_read = false;
                self.text_offered = false;
                self.announced = Announced::Files(descriptors);
                self.refusals = 0;
                self.announce_at = None;
                messages.into()
            }
            Err(e) => {
                self.note(format!("failed: announcing files: {e}"));
                listener.on_notice("This remote desktop does not accept files from the clipboard.".into());
                self.announce(channel, text)
            }
        }
    }

    fn provide_text(&mut self, channel: &mut CliprdrClient, text: Option<String>) -> Vec<SvcMessage> {
        if self.text_requests.pop_front().is_none() {
            // Nothing was asked for, or it timed out.
            self.note("app: an answer nobody is waiting for; dropped");
            return Vec::new();
        }
        let response = match text {
            Some(text) if self.text_offered => {
                self.note("app: handed the text over");
                FormatDataResponse::new_unicode_string(&text_for_remote(&text))
            }
            Some(_) => {
                self.note("app: the text is no longer on offer; refused");
                FormatDataResponse::new_error()
            }
            None => {
                self.note("app: has no text to give; refused");
                FormatDataResponse::new_error()
            }
        };
        let answer = channel.submit_format_data(response);
        self.sent("answering with text", answer)
    }

    fn fetch_text(&mut self, channel: &mut CliprdrClient) -> Vec<SvcMessage> {
        if !self.ready {
            self.note("fetch: the channel is not open");
            return Vec::new();
        }
        let request = channel.initiate_paste(ClipboardFormatId::CF_UNICODETEXT);
        let messages = self.sent("asking for the remote's text", request);
        if !messages.is_empty() {
            self.fetches += 1;
            self.note("fetch: asking the remote for its text");
        }
        messages
    }

    fn file_contents_read(
        &mut self,
        channel: &mut CliprdrClient,
        response: FileContentsResponse<'static>,
    ) -> Vec<SvcMessage> {
        self.file_reads = self.file_reads.saturating_sub(1);
        let answer = channel.submit_file_contents(response);
        self.sent("answering with file contents", answer)
    }

    fn refuse_data(&mut self, channel: &mut CliprdrClient) -> Vec<SvcMessage> {
        let refusal = channel.submit_format_data(FormatDataResponse::new_error());
        self.sent("refusing", refusal)
    }

    fn handle(
        &mut self,
        event: ClipboardEvent,
        channel: &mut CliprdrClient,
        listener: &Arc<dyn RdpListener>,
        work: &mpsc::UnboundedSender<Work>,
    ) -> Vec<SvcMessage> {
        match event {
            // The remote is ready for this side's list: an empty one while
            // the channel opens, since nothing is shared until the app
            // offers it. A remote that says so again later has started its
            // clipboard over and hears what stands; an empty list then
            // would take this side's offer back.
            ClipboardEvent::FormatListWanted => {
                self.note(if self.ready {
                    "channel: the remote started over; announcing again"
                } else {
                    "channel: the remote is ready; sending capabilities and this side's list"
                });
                self.refusals = 0;
                self.announce_at = None;
                self.send_announcement(channel)
            }
            ClipboardEvent::Ready => {
                self.ready = true;
                self.note("channel: open");
                let messages = match self.waiting_offer.take() {
                    Some((has_text, files)) => self.offer(channel, has_text, files, work),
                    None => Vec::new(),
                };
                listener.on_clipboard_ready();
                messages
            }
            ClipboardEvent::ListAnswered(accepted) => {
                self.list_answered(accepted, listener);
                Vec::new()
            }
            ClipboardEvent::RemoteCopied { has_text, formats } => {
                self.note(format!(
                    "remote: copied, formats {formats:?}, {}",
                    if has_text { "text among them" } else { "no text" }
                ));
                // The remote clipboard is no longer ours to serve.
                self.generation += 1;
                self.text_offered = false;
                self.files = None;
                self.announced = Announced::Nothing;
                self.refusals = 0;
                self.announce_at = None;
                listener.on_clipboard_remote_changed(has_text);
                Vec::new()
            }
            ClipboardEvent::DataRequested(format) => {
                let number = format.value();
                if !self.text_offered {
                    self.note(format!("remote: asks for format {number}; refused, no text is on offer"));
                    self.refuse_data(channel)
                } else if format != ClipboardFormatId::CF_UNICODETEXT {
                    self.note(format!(
                        "remote: asks for format {number}; refused, only text (format 13) is on offer"
                    ));
                    self.refuse_data(channel)
                } else if self.text_requests.len() >= MAX_TEXT_REQUESTS {
                    self.note("remote: asks for the text; refused, too many requests are waiting");
                    self.refuse_data(channel)
                } else {
                    self.note("remote: asks for the text; asking the app");
                    self.text_requests.push_back(Instant::now() + CLIPBOARD_TEXT_WAIT);
                    listener.on_clipboard_text_requested();
                    Vec::new()
                }
            }
            ClipboardEvent::RemoteText(text) => {
                // Only text this side asked for is passed on.
                if self.fetches == 0 {
                    self.note("remote: sent text nobody asked for; dropped");
                    return Vec::new();
                }
                self.fetches -= 1;
                match text {
                    Some(text) => {
                        self.note("remote: sent its text");
                        listener.on_clipboard_text(text);
                    }
                    None => self.note("remote: had no text to send"),
                }
                Vec::new()
            }
            ClipboardEvent::FileContentsRequested(request) => {
                // The request names a position in a list this side sent:
                // the locked one it quotes, or the current one.
                let sources = match request.data_id {
                    Some(lock) => self.locked.get_mut(&lock).map(|(files, last_read)| {
                        *last_read = Instant::now();
                        files.clone()
                    }),
                    None => self.files.clone(),
                };
                if !std::mem::replace(&mut self.files_read, true) {
                    self.note("remote: reading the files");
                }
                match sources {
                    Some(sources) if self.file_reads < MAX_FILE_READS => {
                        self.file_reads += 1;
                        let work = work.clone();
                        tokio::task::spawn_blocking(move || {
                            let _ = work.send(Work::FileContents(read_file_contents(&sources, &request)));
                        });
                        Vec::new()
                    }
                    _ => {
                        let refusal = channel.submit_file_contents(FileContentsResponse::new_error(request.stream_id));
                        self.sent("refusing a file", refusal)
                    }
                }
            }
            ClipboardEvent::Locked(lock) => {
                if let Some(files) = &self.files {
                    if self.locked.len() < MAX_CLIPBOARD_LOCKS || self.locked.contains_key(&lock) {
                        self.locked.insert(lock, (files.clone(), Instant::now()));
                    }
                }
                Vec::new()
            }
            ClipboardEvent::Unlocked(lock) => {
                self.locked.remove(&lock);
                Vec::new()
            }
        }
    }

    /// Fails text requests the app did not answer in time, forgets locked
    /// files that are neither on the clipboard nor being read, and lets the
    /// channel expire its own stale state.
    fn housekeeping(&mut self, channel: &mut CliprdrClient) -> Vec<SvcMessage> {
        let mut messages = Vec::new();
        let now = Instant::now();
        while self.text_requests.front().is_some_and(|deadline| *deadline <= now) {
            self.text_requests.pop_front();
            self.note("app: no answer in time; refused");
            messages.extend(self.refuse_data(channel));
        }
        let current = self.files.as_ref();
        self.locked.retain(|_, (files, last_read)| {
            current.is_some_and(|current| Arc::ptr_eq(current, files)) || last_read.elapsed() < CLIPBOARD_LOCK_IDLE
        });
        if self.ready {
            let timeouts = channel.drive_timeouts();
            messages.extend(self.sent("timeouts", timeouts));
        }
        messages
    }
}

/// Until `when`; for ever when there is no such moment.
async fn until(when: Option<Instant>) {
    match when {
        Some(when) => tokio::time::sleep_until(when.into()).await,
        None => std::future::pending().await,
    }
}

async fn next_clipboard_event(events: &mut Option<mpsc::UnboundedReceiver<ClipboardEvent>>) -> Option<ClipboardEvent> {
    match events {
        Some(events) => events.recv().await,
        None => std::future::pending().await,
    }
}

async fn active_session(
    connection: Connection,
    presenter: &mut Presenter<'_>,
    rx: &mut mpsc::UnboundedReceiver<Cmd>,
    shared: &Shared,
) -> Result<Flow, CoreError> {
    let Connection {
        result: connection_result,
        framed,
        clipboard: mut clipboard_events,
    } = connection;
    let listener = presenter.listener;
    let (mut reader, mut writer) = split_tokio_framed(framed);
    let activation_factory = connection_result.activation_factory.clone();
    let mut active_stage = ActiveStageBuilder {
        static_channels: connection_result.static_channels,
        user_channel_id: connection_result.user_channel_id,
        io_channel_id: connection_result.io_channel_id,
        message_channel_id: connection_result.message_channel_id,
        share_id: connection_result.share_id,
        compression_type: connection_result.compression_type,
        enable_server_pointer: connection_result.enable_server_pointer,
        pointer_software_rendering: connection_result.pointer_software_rendering,
    }
    .build();
    let mut input = Database::new();
    let mut pending_resize: Option<(u16, u16, u32, Instant)> = None;
    let mut clipboard = ClipboardSync::default();
    let (work_tx, mut work_rx) = mpsc::unbounded_channel::<Work>();
    let mut housekeeping = tokio::time::interval(Duration::from_secs(2));
    housekeeping.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    let no_framebuffer = || CoreError::Connect("no framebuffer".into());
    let write_failed = |e: std::io::Error| CoreError::Connect(format!("write failed: {e}"));

    loop {
        enum Event {
            Frame(std::io::Result<(ironrdp::pdu::Action, bytes::BytesMut)>),
            Cmd(Option<Cmd>),
            Clipboard(ClipboardEvent),
            AnnounceAgain,
            Work(Work),
            Housekeeping,
        }
        let event = tokio::select! {
            frame = reader.read_pdu() => Event::Frame(frame),
            cmd = rx.recv() => Event::Cmd(cmd),
            Some(event) = next_clipboard_event(&mut clipboard_events) => Event::Clipboard(event),
            _ = until(clipboard.announce_at) => Event::AnnounceAgain,
            Some(work) = work_rx.recv() => Event::Work(work),
            _ = housekeeping.tick() => Event::Housekeeping,
        };

        // Changed pixels are copied to the surface while the image is
        // locked; the app hears about them once it is released.
        let mut notices = Vec::new();
        let mut present = |image: &DecodedImage, outputs: &[ActiveStageOutput]| {
            let regions: Vec<InclusiveRectangle> = outputs
                .iter()
                .filter_map(|output| match output {
                    ActiveStageOutput::GraphicsUpdate(region) => Some(region.clone()),
                    _ => None,
                })
                .collect();
            presenter.present(image, &regions).map(|presented| notices = presented)
        };
        let frame_output = |frame: Vec<u8>| -> Vec<ActiveStageOutput> {
            if frame.is_empty() {
                Vec::new()
            } else {
                vec![ActiveStageOutput::ResponseFrame(frame)]
            }
        };

        let outputs = match event {
            Event::Frame(Err(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => {
                return Err(CoreError::Connect("the server closed the connection unexpectedly".into()));
            }
            Event::Frame(Err(e)) => return Err(CoreError::Connect(format!("connection lost: {e}"))),
            Event::Frame(Ok((action, payload))) => {
                let mut guard = lock_or_recover(&shared.image);
                let image = guard.as_mut().ok_or_else(no_framebuffer)?;
                let outputs = active_stage
                    .process(image, action, &payload, reader.last_read_at())
                    .map_err(|e| CoreError::Connect(format!("session error: {e}")))?;
                // Also when nothing was drawn: the graphics pipeline may
                // have just given the image a new size.
                present(image, &outputs)?;
                outputs
            }
            Event::Cmd(None) | Event::Cmd(Some(Cmd::Close)) => {
                if let Ok(outputs) = active_stage.graceful_shutdown() {
                    for output in outputs {
                        if let ActiveStageOutput::ResponseFrame(frame) = output {
                            let _ = writer.write_all(&frame).await;
                        }
                    }
                }
                return Ok(Flow::Closed {
                    reason: "closed".into(),
                    clean: true,
                });
            }
            Event::Cmd(Some(input_cmd @ (Cmd::Operations(_) | Cmd::ReleaseKeys))) => {
                let events: Vec<FastPathInputEvent> = match input_cmd {
                    Cmd::Operations(ops) => input.apply(ops).into_iter().collect(),
                    _ => input.release_all().into_iter().collect(),
                };
                if events.is_empty() {
                    Vec::new()
                } else {
                    let mut guard = lock_or_recover(&shared.image);
                    let image = guard.as_mut().ok_or_else(no_framebuffer)?;
                    let outputs = active_stage
                        .process_fastpath_input(image, &events)
                        .map_err(|e| CoreError::Connect(format!("input error: {e}")))?;
                    present(image, &outputs)?;
                    outputs
                }
            }
            Event::Cmd(Some(Cmd::Resize { width, height, scale_factor })) => {
                pending_resize = Some((width, height, scale_factor, Instant::now()));
                Vec::new()
            }
            Event::Cmd(Some(Cmd::ClipboardOffer { has_text, files })) => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, |sync, channel| {
                    sync.offer(channel, has_text, files, &work_tx)
                }))
            }
            Event::Cmd(Some(Cmd::ClipboardText(text))) => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, |sync, channel| {
                    sync.provide_text(channel, text)
                }))
            }
            Event::Cmd(Some(Cmd::ClipboardFetchText)) => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, ClipboardSync::fetch_text))
            }
            Event::Clipboard(event) => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, |sync, channel| {
                    sync.handle(event, channel, listener, &work_tx)
                }))
            }
            Event::AnnounceAgain => {
                // Cleared here too: without the channel nothing below runs,
                // and a moment that stays in the past would spin this loop.
                clipboard.announce_at = None;
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, ClipboardSync::announce_again))
            }
            Event::Work(Work::FileOffer { generation, has_text, offer }) => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, |sync, channel| {
                    sync.offer_files(channel, listener, generation, has_text, offer)
                }))
            }
            Event::Work(Work::FileContents(response)) => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, |sync, channel| {
                    sync.file_contents_read(channel, response)
                }))
            }
            Event::Housekeeping => {
                frame_output(on_clipboard_channel(&mut active_stage, &mut clipboard, ClipboardSync::housekeeping))
            }
        };
        for line in clipboard.trace.drain(..) {
            listener.on_clipboard_trace(line);
        }
        presenter.deliver(notices);
        if let Some(pointer) = pointer_change(&outputs) {
            listener.on_pointer_changed(pointer);
        }

        for output in outputs {
            match output {
                ActiveStageOutput::ResponseFrame(frame) => writer.write_all(&frame).await.map_err(write_failed)?,
                ActiveStageOutput::Terminate(reason) => return Ok(ended_by_host(&reason)),
                ActiveStageOutput::DeactivateAll => {
                    let mut activation = activation_factory.create();
                    let mut buf = WriteBuf::new();
                    loop {
                        let written = single_sequence_step_read(&mut reader, &mut activation, &mut buf)
                            .await
                            .map_err(|e| CoreError::Connect(format!("reactivation failed: {e}")))?;
                        if written.size().is_some() {
                            writer.write_all(buf.filled()).await.map_err(write_failed)?;
                        }
                        if let ConnectionActivationState::Finalized {
                            desktop_size,
                            share_id,
                            enable_server_pointer,
                            pointer_software_rendering,
                            static_channel_chunk_size,
                            window_support_level,
                            ..
                        } = activation.connection_activation_state()
                        {
                            let image = DecodedImage::new(PixelFormat::BgrA32, desktop_size.width, desktop_size.height);
                            let presented = presenter.present(&image, &[])?;
                            *lock_or_recover(&shared.image) = Some(image);
                            presenter.deliver(presented);
                            if !active_stage.reactivate(
                                activation.io_channel_id(),
                                activation.user_channel_id(),
                                share_id,
                                enable_server_pointer,
                                pointer_software_rendering,
                                static_channel_chunk_size,
                            ) {
                                return Err(CoreError::Connect("server proposed an invalid channel chunk size".into()));
                            }
                            active_stage.set_window_support_level(window_support_level);
                            pending_resize = None;
                            break;
                        }
                    }
                }
                _ => {}
            }
        }

        if let Some((width, height, scale_factor, since)) = pending_resize {
            match active_stage.display_control_ready() {
                Some(true) => {
                    let messages = {
                        let dvc = active_stage
                            .get_dvc::<DisplayControlClient>()
                            .ok_or_else(|| CoreError::Connect("display control channel vanished".into()))?;
                        let scale = if (100..=500).contains(&scale_factor) { Some(scale_factor) } else { None };
                        dvc.processor()
                            .encode_single_primary_monitor(
                                dvc.channel_id(),
                                u32::from(width),
                                u32::from(height),
                                scale,
                                None,
                            )
                            .map_err(|e| CoreError::Connect(format!("resize request failed: {e}")))?
                    };
                    let frame = active_stage
                        .encode_dvc_messages(messages)
                        .map_err(|e| CoreError::Connect(format!("resize request failed: {e}")))?;
                    writer.write_all(&frame).await.map_err(write_failed)?;
                    // The server answers with a new desktop; clear now so a
                    // second request during it is queued fresh.
                    pending_resize = None;
                }
                Some(false) if since.elapsed() < DISPLAY_CONTROL_WAIT => {}
                _ => return Ok(Flow::Reconnect { width, height, scale_factor }),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use ironrdp::cliprdr::pdu::{
        Capabilities, ClipboardGeneralCapabilityFlags, ClipboardPdu, ClipboardProtocolVersion, FormatDataRequest,
        FormatList, FormatListResponse,
    };
    use ironrdp::svc::SvcProcessor as _;

    use super::*;

    /// What the app is told when the host ends a session with `reason`.
    fn told(reason: GracefulDisconnectReason) -> (String, bool) {
        match ended_by_host(&reason) {
            Flow::Closed { reason, clean } => (reason, clean),
            Flow::Reconnect { .. } => panic!("a session that ended does not start over"),
        }
    }

    /// The reason as it reaches the session when the host names `code`.
    fn named(code: ProtocolIndependentCode) -> GracefulDisconnectReason {
        GracefulDisconnectReason::Other(ErrorInfo::ProtocolIndependentCode(code).description())
    }

    #[test]
    fn a_sign_out_is_the_one_end_by_the_host_that_was_meant() {
        // With the code a host sends for it, and without (an older host
        // only says the user asked).
        assert_eq!(told(named(ProtocolIndependentCode::LogoffByUser)), ("signed out".to_owned(), true));
        assert_eq!(told(GracefulDisconnectReason::UserInitiated), ("signed out".to_owned(), true));
    }

    #[test]
    fn a_host_that_ends_a_session_for_its_own_reasons_gives_them() {
        for (code, why) in [
            (ProtocolIndependentCode::IdleTimeout, "The idle session limit timer on the server has elapsed"),
            (
                ProtocolIndependentCode::DisconnectedByOtherconnection,
                "Another user connected to the server, forcing the disconnection of the current connection",
            ),
            (
                ProtocolIndependentCode::RpcInitiatedDisconnectByuser,
                "The disconnection was initiated by an administrative tool on the server running in the user's session",
            ),
            // Signed out by somebody else: not what this user meant.
            (
                ProtocolIndependentCode::RpcInitiatedLogoff,
                "The disconnection was due to a forced logoff initiated by an administrative tool on the server in another session",
            ),
        ] {
            assert_eq!(told(named(code)), (format!("The host ended the session. {why}."), false));
        }
    }

    #[test]
    fn a_host_that_gives_no_reason_is_still_said_to_have_ended_it() {
        assert_eq!(
            told(GracefulDisconnectReason::ServerInitiated),
            ("The host ended the session.".to_owned(), false)
        );
        // A reason IronRDP did not put a kind in front of is passed on as it is.
        assert_eq!(
            told(GracefulDisconnectReason::Other("domain disconnected".to_owned())),
            ("The host ended the session. domain disconnected.".to_owned(), false)
        );
    }

    /// What the session told the app about the clipboard.
    #[derive(Default)]
    struct Calls(Mutex<Vec<String>>);

    impl Calls {
        fn push(&self, call: impl Into<String>) {
            self.0.lock().unwrap().push(call.into());
        }
    }

    impl RdpListener for Calls {
        fn on_connected(&self, _: u16, _: u16, _: u32) {}
        fn on_desktop_resized(&self, _: u16, _: u16, _: u32) {}
        fn on_region_updated(&self, _: u16, _: u16, _: u16, _: u16) {}
        fn on_pointer_changed(&self, _: RdpPointer) {}
        fn on_error(&self, _: String) {}
        fn on_closed(&self, _: String, _: bool) {}
        fn on_clipboard_ready(&self) {
            self.push("ready");
        }
        fn on_clipboard_remote_changed(&self, has_text: bool) {
            self.push(format!("remote copied, text {has_text}"));
        }
        fn on_clipboard_text(&self, text: String) {
            self.push(format!("text: {text}"));
        }
        fn on_clipboard_text_requested(&self) {
            self.push("text asked for");
        }
        fn on_notice(&self, message: String) {
            self.push(format!("notice: {message}"));
        }
        fn on_clipboard_trace(&self, _: String) {}
    }

    /// This side's end of the clipboard channel, as the session runs it,
    /// with the test playing the remote desktop.
    struct Channel {
        cliprdr: BoundedCliprdr,
        events: mpsc::UnboundedReceiver<ClipboardEvent>,
        sync: ClipboardSync,
        calls: Arc<Calls>,
        listener: Arc<dyn RdpListener>,
        work: mpsc::UnboundedSender<Work>,
        _work_results: mpsc::UnboundedReceiver<Work>,
    }

    const TEXT: u32 = 13;

    fn text_list() -> ClipboardPdu<'static> {
        let formats = [ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)];
        ClipboardPdu::FormatList(FormatList::new_unicode(&formats, true).unwrap())
    }

    fn asks_for(format: u32) -> ClipboardPdu<'static> {
        ClipboardPdu::FormatDataRequest(FormatDataRequest {
            format: ClipboardFormatId::new(format),
        })
    }

    const TAKEN: ClipboardPdu<'static> = ClipboardPdu::FormatListResponse(FormatListResponse::Ok);
    const REFUSED: ClipboardPdu<'static> = ClipboardPdu::FormatListResponse(FormatListResponse::Fail);

    impl Channel {
        fn new() -> Self {
            let (events_tx, events) = mpsc::unbounded_channel();
            let (work, work_results) = mpsc::unbounded_channel();
            let calls = Arc::new(Calls::default());
            Self {
                cliprdr: BoundedCliprdr::new(ClipboardBackend::new(events_tx)),
                events,
                sync: ClipboardSync::default(),
                listener: calls.clone(),
                calls,
                work,
                _work_results: work_results,
            }
        }

        /// What this side sent, a word or two per message.
        fn names(messages: Vec<SvcMessage>) -> Vec<String> {
            messages
                .iter()
                .map(|message| {
                    let bytes = message.encode_unframed_pdu().unwrap();
                    match ironrdp::core::decode::<ClipboardPdu<'_>>(&bytes).unwrap() {
                        ClipboardPdu::Capabilities(_) => "capabilities".to_owned(),
                        ClipboardPdu::TemporaryDirectory(_) => "temporary directory".to_owned(),
                        ClipboardPdu::FormatList(list) => {
                            let formats = list.get_formats(true).unwrap();
                            format!("list {:?}", formats.iter().map(|format| format.id().value()).collect::<Vec<_>>())
                        }
                        ClipboardPdu::FormatListResponse(FormatListResponse::Ok) => "list taken".to_owned(),
                        ClipboardPdu::FormatDataRequest(request) => format!("asks for {}", request.format.value()),
                        ClipboardPdu::FormatDataResponse(response) if response.is_error() => "refusal".to_owned(),
                        ClipboardPdu::FormatDataResponse(response) => {
                            format!("text: {}", response.to_unicode_string().unwrap())
                        }
                        other => format!("{other:?}"),
                    }
                })
                .collect()
        }

        /// The remote sends `pdu`. Returns what this side sends in answer.
        fn remote(&mut self, pdu: ClipboardPdu<'_>) -> Vec<String> {
            let bytes = ironrdp::core::encode_vec(&pdu).unwrap();
            let mut sent = self.cliprdr.process(&bytes).unwrap();
            while let Ok(event) = self.events.try_recv() {
                sent.extend(self.sync.handle(event, &mut self.cliprdr.0, &self.listener, &self.work));
            }
            Self::names(sent)
        }

        /// Something the session does on its own account. Returns what it sends.
        fn session(
            &mut self,
            act: impl FnOnce(&mut ClipboardSync, &mut CliprdrClient) -> Vec<SvcMessage>,
        ) -> Vec<String> {
            Self::names(act(&mut self.sync, &mut self.cliprdr.0))
        }

        fn offer_text(&mut self) -> Vec<String> {
            let work = self.work.clone();
            self.session(|sync, channel| sync.offer(channel, true, Vec::new(), &work))
        }

        /// The log's lines since the last look.
        fn log(&mut self) -> Vec<String> {
            std::mem::take(&mut self.sync.trace)
        }

        /// What the app was told since the last look.
        fn told(&self) -> Vec<String> {
            std::mem::take(&mut *self.calls.0.lock().unwrap())
        }

        /// How long until the announcement is repeated, in seconds, rounded.
        fn again_in(&self) -> Option<u64> {
            let wait = self.sync.announce_at?.saturating_duration_since(Instant::now());
            Some((wait.as_secs_f64()).round() as u64)
        }

        /// The remote's opening: its capabilities, then "ready". Returns
        /// what this side sends: its own, and its first list.
        fn begin(&mut self) -> Vec<String> {
            let flags = ClipboardGeneralCapabilityFlags::USE_LONG_FORMAT_NAMES;
            let capabilities = Capabilities::new(ClipboardProtocolVersion::V2, flags);
            assert!(self.remote(ClipboardPdu::Capabilities(capabilities)).is_empty());
            self.remote(ClipboardPdu::MonitorReady)
        }

        /// A channel with its handshake done.
        fn open() -> Self {
            let mut channel = Self::new();
            channel.begin();
            channel.remote(TAKEN);
            assert_eq!(channel.told(), ["ready"]);
            channel.log();
            channel
        }
    }

    const FIRST_LIST: [&str; 3] = ["capabilities", "temporary directory", "list []"];

    #[test]
    fn the_channel_opens_once_the_remote_takes_the_first_list() {
        let mut channel = Channel::new();
        assert_eq!(channel.begin(), FIRST_LIST);
        assert!(!channel.sync.ready);
        assert!(channel.told().is_empty());
        assert!(channel.remote(TAKEN).is_empty());
        assert!(channel.sync.ready);
        assert_eq!(channel.told(), ["ready"]);
        assert_eq!(channel.again_in(), None);
    }

    #[test]
    fn a_refused_list_is_repeated_more_and_more_slowly() {
        let secs = |refusals, open| announce_again_after(refusals, open).map(|wait| wait.as_secs());
        let offer: Vec<_> = (1..=6).map(|refusals| secs(refusals, true)).collect();
        assert_eq!(offer, [Some(1), Some(2), Some(4), Some(8), Some(16), None], "an offer is given up in the end");
        // The first list never is: without it there is no clipboard.
        let first: Vec<_> = (1..=7).map(|refusals| secs(refusals, false)).collect();
        assert_eq!(first, [Some(1), Some(2), Some(4), Some(8), Some(16), Some(30), Some(30)]);
        assert_eq!(secs(10_000, false), Some(30));
    }

    /// A remote desktop that is not ready for the clipboard when the
    /// session starts refuses the first list. Left at that, the channel
    /// would never open and nothing could be copied either way for as long
    /// as the session lasts.
    #[test]
    fn a_refused_first_list_is_sent_again_until_the_channel_opens() {
        let mut channel = Channel::new();
        channel.begin();
        // Copied on the Mac meanwhile: kept for when the channel is open.
        assert!(channel.offer_text().is_empty());

        assert!(channel.remote(REFUSED).is_empty());
        assert!(!channel.sync.ready);
        assert_eq!(channel.again_in(), Some(1));
        assert_eq!(channel.session(ClipboardSync::announce_again), FIRST_LIST);
        assert_eq!(channel.again_in(), None, "one repeat per refusal");
        assert!(channel.remote(REFUSED).is_empty());
        assert_eq!(channel.again_in(), Some(2));
        // However often: the first list is not given up.
        for _ in 0..20 {
            assert_eq!(channel.session(ClipboardSync::announce_again), FIRST_LIST);
            channel.remote(REFUSED);
        }
        assert_eq!(channel.again_in(), Some(30));
        assert!(channel.told().is_empty(), "nothing to tell the user: {:?}", channel.told());

        assert_eq!(channel.session(ClipboardSync::announce_again), FIRST_LIST);
        // Taken at last: the channel opens and the Mac's text is announced.
        assert_eq!(channel.remote(TAKEN), ["list [13]"]);
        assert!(channel.sync.ready);
        assert_eq!(channel.told(), ["ready"]);
        assert_eq!(channel.again_in(), None);
    }

    /// The remote may refuse a list it cannot take at that moment. The
    /// Mac's clipboard has not changed, so nothing else would announce it
    /// again: a paste on the remote would get what was there before.
    #[test]
    fn a_refused_offer_is_announced_again() {
        let mut channel = Channel::open();
        assert_eq!(channel.offer_text(), ["list [13]"]);
        assert!(channel.remote(REFUSED).is_empty());
        assert_eq!(channel.again_in(), Some(1));
        assert_eq!(channel.session(ClipboardSync::announce_again), ["list [13]"]);
        // Taken this time: that is the end of it.
        assert!(channel.remote(TAKEN).is_empty());
        assert_eq!(channel.again_in(), None);
        assert_eq!(channel.sync.refusals, 0);
        // And the text is the remote's to paste.
        assert!(channel.remote(asks_for(TEXT)).is_empty());
        assert_eq!(channel.told(), ["text asked for"]);
    }

    #[test]
    fn an_offer_refused_time_and_again_is_given_up_and_the_user_told() {
        let mut channel = Channel::open();
        channel.offer_text();
        for refusal in 1..=5 {
            channel.remote(REFUSED);
            assert!(channel.again_in().is_some(), "after refusal {refusal}");
            assert_eq!(channel.session(ClipboardSync::announce_again), ["list [13]"]);
        }
        assert!(channel.told().is_empty());
        channel.remote(REFUSED);
        assert_eq!(channel.again_in(), None);
        let told = channel.told();
        assert_eq!(told.len(), 1, "{told:?}");
        assert!(told[0].starts_with("notice: The remote desktop is not taking"), "{told:?}");

        // The next copy on the Mac starts afresh.
        assert_eq!(channel.offer_text(), ["list [13]"]);
        channel.remote(REFUSED);
        assert_eq!(channel.again_in(), Some(1));
    }

    #[test]
    fn a_copy_on_the_remote_ends_the_repeating() {
        let mut channel = Channel::open();
        channel.offer_text();
        channel.remote(REFUSED);
        assert!(channel.again_in().is_some());
        assert_eq!(channel.remote(text_list()), ["list taken"]);
        assert_eq!(channel.again_in(), None, "the clipboard is the remote's now");
    }

    /// A remote desktop whose clipboard starts over (its helper was
    /// restarted) asks for the list again. It is to get what stands, not
    /// an empty list that takes the Mac's offer back.
    #[test]
    fn a_remote_that_starts_over_is_told_what_stands() {
        let mut channel = Channel::open();
        channel.offer_text();
        channel.remote(TAKEN);
        assert_eq!(channel.remote(ClipboardPdu::MonitorReady), ["list [13]"]);
        assert!(channel.sync.text_offered);
    }

    /// The log is for finding out why a paste did not arrive. It says what
    /// happened, in order, and nothing of what was copied: no text, no
    /// length.
    #[test]
    fn the_log_says_what_happened_and_nothing_of_what_was_copied() {
        let mut channel = Channel::new();
        channel.begin();
        assert_eq!(
            channel.log(),
            ["channel: the remote is ready; sending capabilities and this side's list", "announced: nothing"]
        );
        channel.remote(TAKEN);
        assert_eq!(channel.log(), ["channel: open", "remote: took the list"]);

        // The Mac to the remote.
        channel.offer_text();
        channel.remote(TAKEN);
        assert_eq!(channel.log(), ["offer: text", "announced: text", "remote: took the list"]);
        channel.remote(asks_for(TEXT));
        let answer = channel.session(|sync, channel| sync.provide_text(channel, Some("s3cret pässword".into())));
        assert_eq!(answer, ["text: s3cret pässword"]);
        assert_eq!(channel.log(), ["remote: asks for the text; asking the app", "app: handed the text over"]);
        channel.remote(asks_for(TEXT));
        assert_eq!(channel.session(|sync, channel| sync.provide_text(channel, None)), ["refusal"]);
        assert_eq!(channel.log(), ["remote: asks for the text; asking the app", "app: has no text to give; refused"]);
        assert_eq!(channel.remote(asks_for(2)), ["refusal"]);
        assert_eq!(channel.log(), ["remote: asks for format 2; refused, only text (format 13) is on offer"]);
        assert!(channel.session(|sync, channel| sync.provide_text(channel, Some("unasked".into()))).is_empty());
        assert_eq!(channel.log(), ["app: an answer nobody is waiting for; dropped"]);

        // A list the remote refuses, and the repeat.
        channel.offer_text();
        channel.remote(REFUSED);
        channel.session(ClipboardSync::announce_again);
        assert_eq!(
            channel.log(),
            [
                "offer: text",
                "announced: text",
                "remote: refused the list (1 in a row); announcing again in 1 s",
                "announcing again",
                "announced: text",
            ]
        );

        // The remote to the Mac.
        channel.remote(text_list());
        assert_eq!(channel.log(), ["remote: copied, formats [13], text among them"]);
        assert_eq!(channel.session(ClipboardSync::fetch_text), ["asks for 13"]);
        let text = FormatDataResponse::new_unicode_string("remote words");
        channel.remote(ClipboardPdu::FormatDataResponse(text));
        assert_eq!(channel.log(), ["fetch: asking the remote for its text", "remote: sent its text"]);
        // What the Mac offered before no longer stands.
        assert_eq!(channel.remote(asks_for(TEXT)), ["refusal"]);
        assert_eq!(channel.log(), ["remote: asks for format 13; refused, no text is on offer"]);

        channel.session(|sync, channel| {
            let work = mpsc::unbounded_channel().0;
            sync.offer(channel, false, Vec::new(), &work)
        });
        assert_eq!(channel.log(), ["offer: nothing", "announced: nothing"]);

        assert_eq!(
            channel.told(),
            ["ready", "text asked for", "text asked for", "remote copied, text true", "text: remote words"]
        );
    }

    fn decoded(width: u16, height: u16, hotspot: (u16, u16), bytes: usize) -> DecodedPointer {
        DecodedPointer {
            width,
            height,
            hotspot_x: hotspot.0,
            hotspot_y: hotspot.1,
            bitmap_data: vec![0x7F; bytes],
        }
    }

    fn shape(width: u16, height: u16, hotspot: (u16, u16), bytes: usize) -> RdpPointer {
        RdpPointer::Shape {
            width,
            height,
            hotspot_x: hotspot.0,
            hotspot_y: hotspot.1,
            rgba: vec![0x7F; bytes],
        }
    }

    #[test]
    fn a_pointer_larger_than_a_server_may_send_is_refused() {
        assert_eq!(pointer_shape(&decoded(2, 3, (1, 2), 24)), shape(2, 3, (1, 2), 24));
        // 384 pixels a side is the most this client says it takes.
        assert_eq!(pointer_shape(&decoded(384, 384, (0, 0), 384 * 384 * 4)), shape(384, 384, (0, 0), 384 * 384 * 4));
        assert_eq!(pointer_shape(&decoded(385, 2, (0, 0), 385 * 2 * 4)), RdpPointer::Default);
        assert_eq!(pointer_shape(&decoded(2, 385, (0, 0), 2 * 385 * 4)), RdpPointer::Default);
    }

    #[test]
    fn a_pointer_whose_pixels_do_not_match_its_size_is_refused() {
        assert_eq!(pointer_shape(&decoded(2, 2, (0, 0), 15)), RdpPointer::Default);
        assert_eq!(pointer_shape(&decoded(2, 2, (0, 0), 20)), RdpPointer::Default);
    }

    #[test]
    fn a_pointer_of_no_size_is_a_hidden_pointer() {
        assert_eq!(pointer_shape(&decoded(0, 0, (0, 0), 0)), RdpPointer::Hidden);
        assert_eq!(pointer_shape(&decoded(0, 7, (0, 0), 0)), RdpPointer::Hidden);
    }

    #[test]
    fn a_hot_spot_outside_the_picture_is_brought_to_its_edge() {
        assert_eq!(pointer_shape(&decoded(2, 3, (9, 9), 24)), shape(2, 3, (1, 2), 24));
    }

    #[test]
    fn only_remotefx_is_advertised() {
        let codecs = remotefx_only();
        assert_eq!(codecs.0.len(), 1);
        assert!(matches!(codecs.0[0].property, CodecProperty::RemoteFx(_)));
    }

    #[test]
    fn desktop_sizes_are_made_acceptable() {
        let size = |w, h| {
            let s = rdp_desktop_size(w, h);
            (s.width, s.height)
        };
        // Already fine.
        assert_eq!(size(1280, 800), (1280, 800));
        // A Retina pane: width down to a multiple of 4, height stays even.
        assert_eq!(size(2114, 1588), (2112, 1588));
        assert_eq!(size(2115, 1589), (2112, 1588));
        assert_eq!(size(1283, 801), (1280, 800));
        // Limits from MS-RDPEDISP.
        assert_eq!(size(0, 0), (200, 200));
        assert_eq!(size(50, 199), (200, 200));
        assert_eq!(size(20_000, 9_001), (8192, 8192));
        for w in 200..260 {
            assert_eq!(rdp_desktop_size(w, 300).width % 4, 0);
        }
    }
}

