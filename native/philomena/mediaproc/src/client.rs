use std::collections::{HashMap, HashSet};
use std::ffi::OsString;
use std::path::Path;
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::{
    CHUNK_SIZE, CommandReply, ExecuteCommandError, MAX_BYTES, MAX_FRAME, MediaProcessorClient,
    Sizes,
};
use std::sync::LazyLock;
use tarpc::context::Context;

#[derive(Default)]
struct CallParameters {
    /// Mapping from replaced name to original name.
    replacements: HashMap<String, String>,
    /// List of post-processed arguments.
    arguments: Vec<String>,
}

/// List of file extensions which can be forwarded.
static FORWARDED_EXTS: LazyLock<HashSet<OsString>> = LazyLock::new(|| {
    vec![
        "gif", "jpg", "jpeg", "png", "svg", "webm", "webp", "mp4", "icc",
    ]
    .into_iter()
    .map(Into::into)
    .collect()
});

fn forwarded_ext(path: &Path) -> Option<&str> {
    match path.extension() {
        Some(ext) if FORWARDED_EXTS.contains(ext) => ext.to_str(),
        _ => None,
    }
}

fn create_replacements(arguments: impl Iterator<Item = String>) -> CallParameters {
    // Maps original name to replaced name.
    let mut processed = HashMap::<String, String>::new();
    let mut counter: usize = 0;

    let mut output = CallParameters::default();

    output.arguments = arguments
        .map(|arg| {
            let path = Path::new(&arg);

            // Avoid adding additional replacements if the same file is passed multiple times.
            if let Some(replaced_name) = processed.get(&arg) {
                return replaced_name.clone();
            }

            // Only try things that look like paths.
            if !path.is_absolute() {
                return arg;
            }

            // Directories and command options aren't media inputs.
            if !path.is_file() {
                return arg;
            };

            // Only forward extension if extension is in allow list.
            let replaced_name = match forwarded_ext(path) {
                Some(ext) => format!("{}.{}", counter, ext),
                None => format!("{}", counter),
            };

            counter = counter.saturating_add(1);

            processed.insert(arg.clone(), replaced_name.clone()); // original -> replaced
            output.replacements.insert(replaced_name.clone(), arg); // replaced -> original

            replaced_name
        })
        .collect();

    output
}

fn local(_: std::io::Error) -> ExecuteCommandError {
    ExecuteCommandError::LocalFilesystemError
}

async fn stage(
    client: &MediaProcessorClient,
    context: Context,
    name: &str,
    path: &str,
) -> Result<(), ExecuteCommandError> {
    let mut file = tokio::fs::File::open(path).await.map_err(local)?;
    let size = file.metadata().await.map_err(local)?.len();
    if size > MAX_BYTES {
        return Err(ExecuteCommandError::InvalidTransfer);
    }

    let mut offset = 0;
    // Always send the first frame so an empty output placeholder is created.
    loop {
        let len = (size - offset).min(CHUNK_SIZE as u64);
        let mut bytes = vec![0; len as usize];
        file.read_exact(&mut bytes).await.map_err(local)?;
        client
            .stage(context, name.to_string(), offset, bytes)
            .await
            .map_err(|_| ExecuteCommandError::UnknownError)??;
        offset += len;
        if offset == size {
            return Ok(());
        }
    }
}

async fn update_replacements(
    client: &MediaProcessorClient,
    context: Context,
    replacements: HashMap<String, String>,
    changed: Sizes,
) -> Result<(), ExecuteCommandError> {
    for (name, size) in changed {
        let path = Path::new(
            replacements
                .get(&name)
                .ok_or(ExecuteCommandError::InvalidFileMapName)?,
        );
        if size > MAX_BYTES {
            return Err(ExecuteCommandError::InvalidTransfer);
        }
        // Never leave a half-written original if the processor disconnects.
        let parent = path
            .parent()
            .ok_or(ExecuteCommandError::InvalidFileMapName)?;
        let temp = tempfile::NamedTempFile::new_in(parent).map_err(local)?;
        let mut file = tokio::fs::File::from_std(temp.reopen().map_err(local)?);
        let mut offset = 0;
        while offset < size {
            let bytes = client
                .read_chunk(context, name.clone(), offset)
                .await
                .map_err(|_| ExecuteCommandError::UnknownError)??;
            let expected = (size - offset).min(CHUNK_SIZE as u64);
            if bytes.len() as u64 != expected {
                return Err(ExecuteCommandError::InvalidTransfer);
            }
            file.write_all(&bytes).await.map_err(local)?;
            offset += expected;
        }
        file.flush().await.map_err(local)?;
        drop(file);
        let permissions = std::fs::metadata(path).map_err(local)?.permissions();
        temp.as_file().set_permissions(permissions).map_err(local)?;
        temp.persist(path)
            .map_err(|_| ExecuteCommandError::LocalFilesystemError)?;
    }
    Ok(())
}

fn context_with_1_hour_deadline() -> Context {
    let mut context = Context::current();
    context.deadline = Instant::now() + Duration::from_secs(60 * 60);
    context
}

pub async fn execute_command(
    client: &MediaProcessorClient,
    program: String,
    arguments: Vec<String>,
) -> Result<CommandReply, ExecuteCommandError> {
    let context = context_with_1_hour_deadline();
    let call_params = create_replacements(arguments.into_iter());
    for (name, path) in &call_params.replacements {
        stage(client, context, name, path).await?;
    }
    let (reply, changed) = client
        .execute_command(context, program, call_params.arguments)
        .await
        .map_err(|_| ExecuteCommandError::UnknownError)??;

    if reply.status == 0 {
        update_replacements(client, context, call_params.replacements, changed).await?;
    }

    Ok(reply)
}

pub async fn get_mime(
    client: &MediaProcessorClient,
    path: &str,
) -> Result<String, ExecuteCommandError> {
    let context = context_with_1_hour_deadline();
    stage(client, context, "0", path).await?;

    client
        .get_mime(context)
        .await
        .map_err(|_| ExecuteCommandError::UnknownError)?
}

pub async fn connect_to_socket_server(server_addr: &str) -> Option<MediaProcessorClient> {
    let codec = tarpc::tokio_serde::formats::Bincode::default;

    for addr in tokio::net::lookup_host(server_addr).await.ok()? {
        let mut transport = tarpc::serde_transport::tcp::connect(addr, codec);
        transport.config_mut().max_frame_length(MAX_FRAME);

        let transport = match transport.await {
            Ok(transport) => transport,
            _ => continue,
        };

        return Some(
            MediaProcessorClient::new(tarpc::client::Config::default(), transport).spawn(),
        );
    }

    None
}
