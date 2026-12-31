use command_server::Job;
use std::net::SocketAddr;
use std::sync::Arc;
use tokio::sync::Mutex;

use clap::Parser;
use futures::{Future, StreamExt, future};
use mediaproc::{CommandReply, ExecuteCommandError, MAX_FRAME, MediaProcessor, Sizes};
use tarpc::context;
use tarpc::server::Channel;

mod command_server;
mod signal;

#[derive(Parser, Debug)]
#[command(version, about = "RPC Media Processor Server", long_about = None)]
struct Arguments {
    /// Socket address to bind to, like 127.0.0.1:1500
    server_addr: SocketAddr,
}

#[derive(Clone)]
struct MediaProcessorServer(Arc<Mutex<Job>>);

impl MediaProcessor for MediaProcessorServer {
    async fn stage(
        self,
        _: context::Context,
        name: String,
        offset: u64,
        chunk: Vec<u8>,
    ) -> Result<(), ExecuteCommandError> {
        self.0.lock().await.stage(name, offset, &chunk).await
    }

    async fn read_chunk(
        self,
        _: context::Context,
        name: String,
        offset: u64,
    ) -> Result<Vec<u8>, ExecuteCommandError> {
        self.0.lock().await.read_chunk(&name, offset).await
    }

    async fn execute_command(
        self,
        _: context::Context,
        program: String,
        arguments: Vec<String>,
    ) -> Result<(CommandReply, Sizes), ExecuteCommandError> {
        self.0
            .lock()
            .await
            .execute_command(program, arguments)
            .await
    }

    async fn get_mime(self, _: context::Context) -> Result<String, ExecuteCommandError> {
        self.0.lock().await.get_mime().await
    }
}

fn main() {
    env_logger::init();

    let args = Arguments::parse();

    serve(&args);
}

async fn spawn(fut: impl Future<Output = ()> + Send + 'static) {
    tokio::spawn(fut);
}

#[tokio::main]
async fn serve(args: &Arguments) {
    signal::install_handlers();

    let codec = tarpc::tokio_serde::formats::Bincode::default;
    let mut listener = tarpc::serde_transport::tcp::listen(args.server_addr, codec)
        .await
        .unwrap();

    listener.config_mut().max_frame_length(MAX_FRAME);
    listener
        // Ignore accept errors.
        .filter_map(|r| future::ready(r.ok()))
        .map(tarpc::server::BaseChannel::with_defaults)
        .map(|channel| {
            tokio::spawn(async move {
                if let Ok(job) = Job::new() {
                    let server = MediaProcessorServer(Arc::new(Mutex::new(job)));
                    channel.execute(server.serve()).for_each(spawn).await;
                }
            });
        })
        .collect()
        .await
}
