//! canvas: pixel-stream companion for the panel's Arrange view.
//!
//!   displays-helper canvas <socket> <state-file>
//!
//! Speaks Noctalia's pixel-stream companion protocol (v1) on a
//! SOCK_SEQPACKET Unix socket: the shell sends HELLO {1, 1} then
//! REQUEST {2, 0}; we answer a REQUEST with BUFFER {1, id, w, h}
//! (once per buffer per connection, with the memfd attached via
//! SCM_RIGHTS) followed by FRAME {2, id}. Frames are rendered from
//! the JSON state file the panel rewrites on every drag move:
//!
//!   { "width": 520, "height": 320,
//!     "colors": { "bg": "#11111b", "rect": "#313244",
//!                 "border": "#7f849c", "text": "#cdd6f4",
//!                 "accent": "#89b4fa", "active": "#45475a" },
//!     "rects": [ { "x": 0, "y": 0, "w": 200, "h": 120,
//!                  "label": "1 DP-5", "sub": "1920X1080",
//!                  "active": false } ] }
//!
//! Rect coordinates are canvas pixels. Text is rasterized with the
//! built-in 5x7 font below (digits, uppercase letters, '-', '.',
//! ':', space) — all the panel's labels need after uppercasing.
//!
//! Lifecycle: a second instance finding a live listener exits at
//! once (a stale socket file is unlinked and taken over). The
//! process exits when no client has connected within 30 s of start,
//! or ~10 s after the last client disconnects, so closing the
//! Arrange view lets it die on its own.

use std::fs::File;
use std::io;
use std::os::unix::io::{AsRawFd, FromRawFd, RawFd};
use std::path::Path;
use std::time::{Duration, Instant};

const MSG_HELLO: u32 = 1;
const MSG_REQUEST: u32 = 2;
const MSG_BUFFER: u32 = 1;
const MSG_FRAME: u32 = 2;
const PROTOCOL_VERSION: u32 = 1;

const FIRST_CONNECT_GRACE: Duration = Duration::from_secs(30);
const DISCONNECT_GRACE: Duration = Duration::from_secs(10);
const POLL_MS: i32 = 100;

const DEFAULT_W: u32 = 520;
const DEFAULT_H: u32 = 320;

// ---------------------------------------------------------------------------
// Small utilities
// ---------------------------------------------------------------------------

fn fnv1a(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf29ce484222325;
    for &b in bytes {
        hash ^= b as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    hash
}

/// Parse "#RRGGBB" or "#RRGGBBAA" into (r, g, b); None when malformed.
fn parse_color(s: &str) -> Option<(u8, u8, u8)> {
    let hex = s.strip_prefix('#')?;
    if hex.len() != 6 && hex.len() != 8 {
        return None;
    }
    let v = |i: usize| u8::from_str_radix(&hex[i..i + 2], 16).ok();
    Some((v(0)?, v(2)?, v(4)?))
}

fn color_or(state: &serde_json::Value, key: &str, fallback: (u8, u8, u8)) -> (u8, u8, u8) {
    state
        .get("colors")
        .and_then(|c| c.get(key))
        .and_then(|v| v.as_str())
        .and_then(parse_color)
        .unwrap_or(fallback)
}

// ---------------------------------------------------------------------------
// 5x7 font. Each glyph is 7 rows of 5 bits; bit 4 is the leftmost
// column. Advance is 6 units per character at scale 1.
// ---------------------------------------------------------------------------

fn glyph(c: char) -> [u8; 7] {
    match c {
        '0' => [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        '1' => [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        '2' => [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
        '3' => [0x0E, 0x11, 0x01, 0x06, 0x01, 0x11, 0x0E],
        '4' => [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        '5' => [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        '6' => [0x0E, 0x11, 0x10, 0x1E, 0x11, 0x11, 0x0E],
        '7' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        '8' => [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        '9' => [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x11, 0x0E],
        'A' => [0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'B' => [0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E],
        'C' => [0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E],
        'D' => [0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E],
        'E' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F],
        'F' => [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
        'G' => [0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0E],
        'H' => [0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        'I' => [0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E],
        'J' => [0x07, 0x01, 0x01, 0x01, 0x01, 0x11, 0x0C],
        'K' => [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
        'L' => [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
        'M' => [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
        'N' => [0x11, 0x11, 0x13, 0x15, 0x19, 0x11, 0x11],
        'O' => [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'P' => [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
        'Q' => [0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D],
        'R' => [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
        'S' => [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
        'T' => [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        'U' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        'V' => [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
        'W' => [0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11],
        'X' => [0x11, 0x0A, 0x04, 0x04, 0x04, 0x0A, 0x11],
        'Y' => [0x11, 0x0A, 0x04, 0x04, 0x04, 0x04, 0x04],
        'Z' => [0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F],
        '-' => [0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00],
        '.' => [0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C],
        ':' => [0x00, 0x0C, 0x0C, 0x00, 0x0C, 0x0C, 0x00],
        _ => [0x00; 7],
    }
}

fn text_width(text: &str, scale: i32) -> i32 {
    if text.is_empty() {
        0
    } else {
        text.chars().count() as i32 * 6 * scale - scale
    }
}

// ---------------------------------------------------------------------------
// Rasterizer: an RGBA frame plus the state renderer.
// ---------------------------------------------------------------------------

struct Canvas {
    w: i32,
    h: i32,
    px: Vec<u8>,
}

impl Canvas {
    fn new(w: i32, h: i32) -> Canvas {
        Canvas {
            w,
            h,
            px: vec![0; (w * h * 4) as usize],
        }
    }

    fn set(&mut self, x: i32, y: i32, c: (u8, u8, u8)) {
        if x < 0 || y < 0 || x >= self.w || y >= self.h {
            return;
        }
        let i = ((y * self.w + x) * 4) as usize;
        self.px[i] = c.0;
        self.px[i + 1] = c.1;
        self.px[i + 2] = c.2;
        self.px[i + 3] = 255;
    }

    fn fill_rect(&mut self, x: i32, y: i32, w: i32, h: i32, c: (u8, u8, u8)) {
        for yy in y..y + h {
            for xx in x..x + w {
                self.set(xx, yy, c);
            }
        }
    }

    fn stroke_rect(&mut self, x: i32, y: i32, w: i32, h: i32, thickness: i32, c: (u8, u8, u8)) {
        if w <= 0 || h <= 0 {
            return;
        }
        self.fill_rect(x, y, w, thickness, c);
        self.fill_rect(x, y + h - thickness, w, thickness, c);
        self.fill_rect(x, y, thickness, h, c);
        self.fill_rect(x + w - thickness, y, thickness, h, c);
    }

    fn text(&mut self, x: i32, y: i32, scale: i32, text: &str, c: (u8, u8, u8)) {
        let mut cx = x;
        for ch in text.chars() {
            let g = glyph(ch.to_ascii_uppercase());
            for (row, &bits) in g.iter().enumerate() {
                for col in 0..5 {
                    if bits & (0x10 >> col) != 0 {
                        self.fill_rect(
                            cx + col * scale,
                            y + row as i32 * scale,
                            scale,
                            scale,
                            c,
                        );
                    }
                }
            }
            cx += 6 * scale;
        }
    }

    fn text_centered(&mut self, cx: i32, y: i32, scale: i32, text: &str, c: (u8, u8, u8)) {
        self.text(cx - text_width(text, scale) / 2, y, scale, text, c);
    }
}

/// The canvas size a state asks for, clamped to the protocol limits.
fn state_size(state: &serde_json::Value) -> (u32, u32) {
    let dim = |key: &str, fallback: u32| {
        state
            .get(key)
            .and_then(|v| v.as_u64())
            .map(|v| v.clamp(1, 4096) as u32)
            .unwrap_or(fallback)
    };
    let w = dim("width", DEFAULT_W);
    let h = dim("height", DEFAULT_H);
    if (w as u64) * (h as u64) > 4_194_304 {
        (DEFAULT_W, DEFAULT_H)
    } else {
        (w, h)
    }
}

fn render(state: &serde_json::Value) -> Canvas {
    let (w, h) = state_size(state);
    let mut canvas = Canvas::new(w as i32, h as i32);
    let bg = color_or(state, "bg", (0x11, 0x11, 0x1b));
    let rect_fill = color_or(state, "rect", (0x31, 0x32, 0x44));
    let active_fill = color_or(state, "active", (0x45, 0x47, 0x5a));
    let border = color_or(state, "border", (0x7f, 0x84, 0x9c));
    let accent = color_or(state, "accent", (0x89, 0xb4, 0xfa));
    let text = color_or(state, "text", (0xcd, 0xd6, 0xf4));
    canvas.fill_rect(0, 0, w as i32, h as i32, bg);

    if let Some(rects) = state.get("rects").and_then(|r| r.as_array()) {
        for r in rects {
            let gi = |key: &str| r.get(key).and_then(|v| v.as_i64()).unwrap_or(0) as i32;
            let (x, y, rw, rh) = (gi("x"), gi("y"), gi("w"), gi("h"));
            if rw <= 0 || rh <= 0 {
                continue;
            }
            let active = r.get("active").and_then(|v| v.as_bool()).unwrap_or(false);
            canvas.fill_rect(x, y, rw, rh, if active { active_fill } else { rect_fill });
            canvas.stroke_rect(x, y, rw, rh, 2, if active { accent } else { border });
            let label = r.get("label").and_then(|v| v.as_str()).unwrap_or("");
            let sub = r.get("sub").and_then(|v| v.as_str()).unwrap_or("");
            let cx = x + rw / 2;
            // Label at scale 2 when it fits, else scale 1; the
            // resolution line sits under it when there is room.
            let label_scale = if text_width(label, 2) <= rw - 12 { 2 } else { 1 };
            let label_h = 7 * label_scale;
            let two_lines = !sub.is_empty() && rh >= label_h + 7 + 20;
            let label_y = if two_lines {
                y + (rh - label_h - 6 - 7) / 2
            } else {
                y + (rh - label_h) / 2
            };
            canvas.text_centered(cx, label_y, label_scale, label, text);
            if two_lines {
                canvas.text_centered(cx, label_y + label_h + 6, 1, sub, border);
            }
        }
    }
    canvas
}

// ---------------------------------------------------------------------------
// Socket plumbing (libc; the std UnixListener cannot do SEQPACKET or
// fd passing).
// ---------------------------------------------------------------------------

fn sockaddr_for(path: &Path) -> io::Result<(libc::sockaddr_un, libc::socklen_t)> {
    let bytes = path.as_os_str().as_encoded_bytes();
    let mut addr: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    if bytes.len() + 1 > addr.sun_path.len() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "socket path too long",
        ));
    }
    addr.sun_family = libc::AF_UNIX as libc::sa_family_t;
    for (i, &b) in bytes.iter().enumerate() {
        addr.sun_path[i] = b as libc::c_char;
    }
    let len = (std::mem::size_of::<libc::sa_family_t>() + bytes.len() + 1) as libc::socklen_t;
    Ok((addr, len))
}

fn socket_with(extra_flags: libc::c_int) -> io::Result<RawFd> {
    let fd = unsafe {
        libc::socket(
            libc::AF_UNIX,
            libc::SOCK_SEQPACKET | libc::SOCK_CLOEXEC | extra_flags,
            0,
        )
    };
    if fd < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(fd)
    }
}

/// True when a live canvas instance already listens on `path`.
fn instance_alive(path: &Path) -> bool {
    let Ok((addr, len)) = sockaddr_for(path) else {
        return false;
    };
    // Blocking on purpose: a nonblocking connect reports EINPROGRESS
    // and would make a live instance look dead.
    let Ok(fd) = socket_with(0) else { return false };
    let rc = unsafe {
        libc::connect(
            fd,
            &addr as *const libc::sockaddr_un as *const libc::sockaddr,
            len,
        )
    };
    let alive = rc == 0;
    unsafe { libc::close(fd) };
    alive
}

fn listen_on(path: &Path) -> io::Result<RawFd> {
    let (addr, len) = sockaddr_for(path)?;
    let fd = socket_with(libc::SOCK_NONBLOCK)?;
    let rc = unsafe {
        libc::bind(
            fd,
            &addr as *const libc::sockaddr_un as *const libc::sockaddr,
            len,
        )
    };
    if rc != 0 {
        let e = io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(e);
    }
    if unsafe { libc::listen(fd, 4) } != 0 {
        let e = io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(e);
    }
    Ok(fd)
}

fn send_packet(fd: RawFd, payload: &[u8]) -> io::Result<()> {
    let rc = unsafe {
        libc::send(fd, payload.as_ptr() as *const libc::c_void, payload.len(), libc::MSG_NOSIGNAL)
    };
    if rc < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

fn send_frame(fd: RawFd, id: u32) -> io::Result<()> {
    let mut payload = [0u8; 8];
    payload[0..4].copy_from_slice(&MSG_FRAME.to_le_bytes());
    payload[4..8].copy_from_slice(&id.to_le_bytes());
    send_packet(fd, &payload)
}

/// BUFFER carries one fd in an SCM_RIGHTS control message.
fn send_buffer(fd: RawFd, id: u32, w: u32, h: u32, buf_fd: RawFd) -> io::Result<()> {
    let mut payload = [0u8; 16];
    payload[0..4].copy_from_slice(&MSG_BUFFER.to_le_bytes());
    payload[4..8].copy_from_slice(&id.to_le_bytes());
    payload[8..12].copy_from_slice(&w.to_le_bytes());
    payload[12..16].copy_from_slice(&h.to_le_bytes());

    let mut iov = libc::iovec {
        iov_base: payload.as_mut_ptr() as *mut libc::c_void,
        iov_len: payload.len(),
    };
    // 32 bytes of control space, 8-aligned: room for one fd's cmsg.
    let mut control = [0u64; 4];
    let control_len = unsafe { libc::CMSG_SPACE(std::mem::size_of::<RawFd>() as u32) } as usize;
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control.as_mut_ptr() as *mut libc::c_void;
    msg.msg_controllen = control_len;
    unsafe {
        let cmsg = libc::CMSG_FIRSTHDR(&msg);
        (*cmsg).cmsg_level = libc::SOL_SOCKET;
        (*cmsg).cmsg_type = libc::SCM_RIGHTS;
        (*cmsg).cmsg_len = libc::CMSG_LEN(std::mem::size_of::<RawFd>() as u32) as usize;
        std::ptr::copy_nonoverlapping(
            &buf_fd as *const RawFd,
            libc::CMSG_DATA(cmsg) as *mut RawFd,
            1,
        );
        if libc::sendmsg(fd, &msg, libc::MSG_NOSIGNAL) < 0 {
            return Err(io::Error::last_os_error());
        }
    }
    Ok(())
}

/// One inbound packet: (type, argument). None on EOF.
fn recv_packet(fd: RawFd) -> io::Result<Option<(u32, u32)>> {
    let mut payload = [0u8; 64];
    let mut control = [0u64; 4];
    let mut iov = libc::iovec {
        iov_base: payload.as_mut_ptr() as *mut libc::c_void,
        iov_len: payload.len(),
    };
    let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
    msg.msg_iov = &mut iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control.as_mut_ptr() as *mut libc::c_void;
    msg.msg_controllen = control.len() * 8;
    let rc = unsafe { libc::recvmsg(fd, &mut msg, 0) };
    if rc < 0 {
        return Err(io::Error::last_os_error());
    }
    if rc == 0 {
        return Ok(None);
    }
    // The shell never sends fds; close any that arrive anyway.
    unsafe {
        let mut cmsg = libc::CMSG_FIRSTHDR(&msg);
        while !cmsg.is_null() {
            if (*cmsg).cmsg_level == libc::SOL_SOCKET && (*cmsg).cmsg_type == libc::SCM_RIGHTS {
                let count = ((*cmsg).cmsg_len - libc::CMSG_LEN(0) as usize) / std::mem::size_of::<RawFd>();
                let data = libc::CMSG_DATA(cmsg) as *const RawFd;
                for i in 0..count {
                    libc::close(*data.add(i));
                }
            }
            cmsg = libc::CMSG_NXTHDR(&msg, cmsg);
        }
    }
    if rc < 8 {
        return Ok(Some((0, 0))); // malformed; caller ignores unknown types
    }
    let ty = u32::from_le_bytes(payload[0..4].try_into().unwrap());
    let arg = u32::from_le_bytes(payload[4..8].try_into().unwrap());
    Ok(Some((ty, arg)))
}

fn wait_readable(fds: &[RawFd], timeout_ms: i32) -> Vec<bool> {
    let mut pfds: Vec<libc::pollfd> = fds
        .iter()
        .map(|&fd| libc::pollfd {
            fd,
            events: libc::POLLIN,
            revents: 0,
        })
        .collect();
    let rc = unsafe { libc::poll(pfds.as_mut_ptr(), pfds.len() as libc::nfds_t, timeout_ms) };
    if rc <= 0 {
        return vec![false; fds.len()];
    }
    pfds.iter()
        .map(|p| p.revents & libc::POLLIN != 0 || p.revents & libc::POLLHUP != 0)
        .collect()
}

// ---------------------------------------------------------------------------
// Shared frame buffers (memfd, sealed against shrinking).
// ---------------------------------------------------------------------------

struct Buffer {
    file: File,
    w: u32,
    h: u32,
}

fn make_buffer(w: u32, h: u32) -> io::Result<Buffer> {
    let name = std::ffi::CString::new("displays-canvas").unwrap();
    let fd = unsafe {
        libc::memfd_create(
            name.as_ptr(),
            libc::MFD_CLOEXEC | libc::MFD_ALLOW_SEALING,
        )
    };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let bytes = (w as usize) * (h as usize) * 4;
    if unsafe { libc::ftruncate(fd, bytes as libc::off_t) } != 0 {
        let e = io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(e);
    }
    if unsafe { libc::fcntl(fd, libc::F_ADD_SEALS, libc::F_SEAL_SHRINK) } != 0 {
        let e = io::Error::last_os_error();
        unsafe { libc::close(fd) };
        return Err(e);
    }
    Ok(Buffer {
        file: unsafe { File::from_raw_fd(fd) },
        w,
        h,
    })
}

impl Buffer {
    fn write(&mut self, pixels: &[u8]) -> io::Result<()> {
        use std::os::unix::fs::FileExt;
        self.file.write_all_at(pixels, 0)
    }
}

// ---------------------------------------------------------------------------
// Main loop
// ---------------------------------------------------------------------------

pub fn run(socket_path: &Path, state_path: &Path) -> i32 {
    if socket_path.exists() {
        if instance_alive(socket_path) {
            eprintln!("displays-helper canvas: another instance is already running");
            return 0;
        }
        let _ = std::fs::remove_file(socket_path);
    }
    let listener = match listen_on(socket_path) {
        Ok(fd) => fd,
        Err(e) => {
            eprintln!("displays-helper canvas: cannot listen on {}: {e}", socket_path.display());
            return 1;
        }
    };
    let code = serve(listener, state_path);
    unsafe { libc::close(listener) };
    let _ = std::fs::remove_file(socket_path);
    code
}

fn serve(listener: RawFd, state_path: &Path) -> i32 {
    let started = Instant::now();
    let mut conn: Option<RawFd> = None;
    let mut last_disconnect: Option<Instant> = None;
    let mut buffers: [Option<Buffer>; 2] = [None, None];
    let mut attached = [false; 2];
    let mut next_buf = 0usize;
    let mut pending_request = false;
    let mut have_sent = false;
    let mut last_hash: u64 = 0;

    loop {
        // Exit timers.
        if conn.is_none() {
            if let Some(since) = last_disconnect {
                if since.elapsed() >= DISCONNECT_GRACE {
                    return 0;
                }
            } else if started.elapsed() >= FIRST_CONNECT_GRACE {
                return 0;
            }
        }

        let mut fds = vec![listener];
        if let Some(c) = conn {
            fds.push(c);
        }
        let ready = wait_readable(&fds, POLL_MS);

        if ready[0] && conn.is_none() {
            let c = unsafe {
                libc::accept4(
                    listener,
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK,
                )
            };
            if c >= 0 {
                conn = Some(c);
                attached = [false; 2];
                have_sent = false;
                pending_request = false;
            }
        }

        if let (Some(c), true) = (conn, ready.get(1).copied().unwrap_or(false)) {
            // Drain every queued packet; SEQPACKET keeps boundaries.
            loop {
                match recv_packet(c) {
                    Ok(Some((MSG_HELLO, version))) => {
                        if version != PROTOCOL_VERSION {
                            unsafe { libc::close(c) };
                            conn = None;
                            last_disconnect = Some(Instant::now());
                            break;
                        }
                        attached = [false; 2];
                        have_sent = false;
                    }
                    Ok(Some((MSG_REQUEST, _))) => {
                        pending_request = true;
                    }
                    Ok(Some(_)) => {} // unknown packet: ignore
                    Ok(None) => {
                        unsafe { libc::close(c) };
                        conn = None;
                        last_disconnect = Some(Instant::now());
                        pending_request = false;
                        break;
                    }
                    Err(ref e) if e.kind() == io::ErrorKind::WouldBlock => break,
                    Err(_) => {
                        unsafe { libc::close(c) };
                        conn = None;
                        last_disconnect = Some(Instant::now());
                        pending_request = false;
                        break;
                    }
                }
            }
        }

        // Answer an outstanding REQUEST once the state is newer than
        // the last frame sent (or nothing was sent on this connection
        // yet — a fresh client always gets a frame immediately).
        if let (Some(c), true) = (conn, pending_request) {
            let raw = std::fs::read(state_path).unwrap_or_default();
            let hash = fnv1a(&raw);
            if !have_sent || hash != last_hash {
                let state: serde_json::Value =
                    serde_json::from_slice(&raw).unwrap_or(serde_json::Value::Null);
                let frame = render(&state);
                let (w, h) = (frame.w as u32, frame.h as u32);
                let idx = next_buf;
                let stale = buffers[idx]
                    .as_ref()
                    .map(|b| b.w != w || b.h != h)
                    .unwrap_or(true);
                if stale {
                    match make_buffer(w, h) {
                        Ok(b) => {
                            buffers[idx] = Some(b);
                            attached[idx] = false;
                        }
                        Err(e) => {
                            eprintln!("displays-helper canvas: memfd failed: {e}");
                            return 1;
                        }
                    }
                }
                let buf = buffers[idx].as_mut().unwrap();
                if buf.write(&frame.px).is_err() {
                    return 1;
                }
                if !attached[idx] {
                    if send_buffer(c, idx as u32, w, h, buf.file.as_raw_fd()).is_err() {
                        continue;
                    }
                    attached[idx] = true;
                }
                if send_frame(c, idx as u32).is_ok() {
                    last_hash = hash;
                    have_sent = true;
                    pending_request = false;
                    next_buf = 1 - idx;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn color_parsing() {
        assert_eq!(parse_color("#89b4fa"), Some((0x89, 0xb4, 0xfa)));
        assert_eq!(parse_color("#89b4fa80"), Some((0x89, 0xb4, 0xfa)));
        assert_eq!(parse_color("89b4fa"), None);
        assert_eq!(parse_color("#xyz"), None);
        assert_eq!(parse_color("#12345"), None);
    }

    #[test]
    fn font_covers_label_alphabet() {
        // Connector names, digits and the resolution separator.
        for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.".chars() {
            assert_ne!(glyph(c), [0; 7], "missing glyph for {c}");
        }
        assert_eq!(text_width("1 DP-5", 1), 6 * 6 - 1);
        assert_eq!(text_width("", 2), 0);
    }

    #[test]
    fn render_empty_state_is_bg_only() {
        let frame = render(&serde_json::Value::Null);
        assert_eq!((frame.w, frame.h), (DEFAULT_W as i32, DEFAULT_H as i32));
        assert!(frame.px.chunks(4).all(|p| p == [0x11, 0x11, 0x1b, 255]));
    }

    #[test]
    fn render_draws_rect_and_clips() {
        let state = serde_json::json!({
            "width": 100, "height": 80,
            "rects": [
                { "x": 10, "y": 10, "w": 60, "h": 40, "label": "1 DP-5", "sub": "1920X1080", "active": true },
                { "x": -20, "y": 60, "w": 40, "h": 40, "label": "2 HDMI-A-1", "sub": "", "active": false },
                { "x": 0, "y": 0, "w": 0, "h": 10, "label": "bad", "sub": "", "active": false }
            ]
        });
        let frame = render(&state);
        assert_eq!((frame.w, frame.h), (100, 80));
        // Active fill at the first rect's centre.
        let i = ((30 * 100 + 40) * 4) as usize;
        assert_eq!(&frame.px[i..i + 4], &[0x45, 0x47, 0x5a, 255]);
        // Accent border on its top edge.
        let i = ((10 * 100 + 40) * 4) as usize;
        assert_eq!(&frame.px[i..i + 4], &[0x89, 0xb4, 0xfa, 255]);
    }

    #[test]
    fn state_size_clamps() {
        let s = serde_json::json!({ "width": 99999, "height": 99999 });
        assert_eq!(state_size(&s), (DEFAULT_W, DEFAULT_H)); // pixel cap
        let s = serde_json::json!({ "width": 99999, "height": 10 });
        assert_eq!(state_size(&s), (4096, 10)); // dimension clamp only
        let s = serde_json::json!({ "width": 640, "height": 360 });
        assert_eq!(state_size(&s), (640, 360));
    }
}
