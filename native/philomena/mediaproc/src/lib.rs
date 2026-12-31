use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

pub mod client;

// Use one connection per invocation. Media bytes never share a frame with
// another input or output, even when a command generates many thumbnails.
pub const CHUNK_SIZE: usize = 1024 * 1024;
pub const MAX_FRAME: usize = 8 * CHUNK_SIZE;
pub const MAX_FILES: usize = 32;
pub const MAX_BYTES: u64 = 512 * CHUNK_SIZE as u64;
pub type Sizes = HashMap<String, u64>;

#[tarpc::service]
pub trait MediaProcessor {
    /// Append to one private input, including empty output placeholders.
    async fn stage(name: String, offset: u64, chunk: Vec<u8>) -> Result<(), ExecuteCommandError>;

    /// Run once and report the sizes of changed files only.
    async fn execute_command(
        program: String,
        arguments: Vec<String>,
    ) -> Result<(CommandReply, Sizes), ExecuteCommandError>;

    async fn get_mime() -> Result<String, ExecuteCommandError>;
    async fn read_chunk(name: String, offset: u64) -> Result<Vec<u8>, ExecuteCommandError>;
}

/// Errors which can occur during command execution.
#[derive(Debug, Deserialize, Serialize)]
pub enum ExecuteCommandError {
    /// Requested program was not allowed to be executed.
    UnpermittedProgram(String),
    /// Failed to launch program.
    ExecutionError,
    /// File map name character was not allowed ('..', '/', '\\').
    InvalidFileMapName,
    InvalidTransfer,
    /// Generic filesystem error.
    RemoteFilesystemError,
    /// Generic filesystem error.
    LocalFilesystemError,
    /// Unknown error.
    UnknownError,
}

/// Enumeration of permitted program names.
pub static PERMITTED_PROGRAMS: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    vec![
        "ffprobe",
        "ffmpeg",
        "gifsicle",
        "image-intensities",
        "jpegtran",
        "magick",
        "mediastat",
        "mediathumb",
        "optipng",
        "safe-rsvg-convert",
        "svgstat",
    ]
    .into_iter()
    .collect()
});

/// Output reply after command execution has finished.
#[derive(Debug, Deserialize, Serialize)]
pub struct CommandReply {
    pub status: u8,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}
