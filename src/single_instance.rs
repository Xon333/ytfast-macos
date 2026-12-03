//! One ytfast at a time, and the command line that drives it. A later launch
//! (`ytfast`, `ytfast next`, `ytfast open <link>`…) sends one line to the
//! running instance over a private socket in the runtime directory, waits
//! until it has been taken in, and exits.
//!
//! The protocol is one line per connection, a word and, for `open`, the link:
//! `show`, `reload-themes`, `toggle`, `play`, `pause`, `next`, `previous`,
//! `like`, `quit`, `open <link>`. The instance closes the connection once the
//! message is handed on, so the sender knows it arrived.

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::time::Duration;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Message {
    /// Bring the window back (a relaunch, `ytfast show`).
    Show,
    /// The Omarchy theme hook's call.
    ReloadThemes,
    Toggle,
    Play,
    Pause,
    Next,
    Previous,
    /// Like or unlike the playing song.
    Like,
    /// Quit for real: playback stops.
    Quit,
    /// Open a YouTube Music or YouTube link (see `links`).
    Open(String),
}

impl Message {
    /// The message a command-line word asks for; `open` takes `argument`.
    pub fn parse(word: &str, argument: Option<&str>) -> Option<Self> {
        Some(match word {
            "show" => Message::Show,
            "reload-themes" => Message::ReloadThemes,
            "toggle" => Message::Toggle,
            "play" => Message::Play,
            "pause" => Message::Pause,
            "next" => Message::Next,
            "previous" => Message::Previous,
            "like" => Message::Like,
            "quit" => Message::Quit,
            "open" => Message::Open(
                argument
                    .map(str::trim)
                    .filter(|link| !link.is_empty() && !link.contains(char::is_whitespace))?
                    .to_owned(),
            ),
            _ => return None,
        })
    }

    fn line(&self) -> String {
        let word = match self {
            Message::Show => "show",
            Message::ReloadThemes => "reload-themes",
            Message::Toggle => "toggle",
            Message::Play => "play",
            Message::Pause => "pause",
            Message::Next => "next",
            Message::Previous => "previous",
            Message::Like => "like",
            Message::Quit => "quit",
            Message::Open(link) => return format!("open {link}\n"),
        };
        format!("{word}\n")
    }
}

/// Sends `message` to a running instance and waits (briefly) until it has
/// been taken in. A missing listener returns `Ok(false)`. After the command
/// was written, an uncertain delivery is an error: retrying could toggle twice.
pub fn notify(runtime: &Path, message: &Message) -> std::io::Result<bool> {
    let stream = match UnixStream::connect(runtime.join("ytfast.sock")) {
        Ok(stream) => stream,
        Err(error)
            if matches!(
                error.kind(),
                std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused
            ) =>
        {
            return Ok(false);
        }
        Err(error) => return Err(error),
    };
    stream.set_read_timeout(Some(Duration::from_secs(2)))?;
    forward(stream, message)?;
    Ok(true)
}

fn forward(mut stream: UnixStream, message: &Message) -> std::io::Result<()> {
    stream.write_all(message.line().as_bytes())?;
    // The newline completes the request. The listener may close immediately,
    // before a sender could half-close its side on macOS.
    match stream.read(&mut [0])? {
        0 => Ok(()),
        _ => Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "unexpected instance acknowledgement",
        )),
    }
}

/// Claims the socket and forwards messages from later launches.
pub fn listen(
    runtime: &Path,
    on_message: impl Fn(Message) + Send + 'static,
) -> std::io::Result<()> {
    let path = runtime.join("ytfast.sock");
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    std::thread::Builder::new()
        .name("ytfast-instance".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
                let mut line = String::new();
                if BufReader::new(&stream)
                    .take(4096)
                    .read_line(&mut line)
                    .is_ok()
                {
                    let line = line.trim();
                    let (word, argument) = match line.split_once(' ') {
                        Some((word, argument)) => (word, Some(argument)),
                        None => (line, None),
                    };
                    match Message::parse(word, argument) {
                        Some(message) => on_message(message),
                        None => log::warn!("ignored an unknown instance message"),
                    }
                }
                // Dropping the stream tells the sender its message arrived.
            }
        })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cli_requires_receipt_from_the_running_instance() {
        let (sender, unresponsive) = UnixStream::pair().unwrap();
        sender
            .set_read_timeout(Some(Duration::from_millis(30)))
            .unwrap();
        let error = forward(sender, &Message::Toggle).unwrap_err();
        assert!(matches!(
            error.kind(),
            std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
        ));
        let mut line = String::new();
        BufReader::new(unresponsive).read_line(&mut line).unwrap();
        assert_eq!(
            line, "toggle\n",
            "a command with uncertain delivery must not be sent twice"
        );
    }
}
