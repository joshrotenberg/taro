//! Spike: `taro` as one binary. A Luau VM with Lune's libraries runs the Taro CLI from the
//! bytecode that build.rs embeds. Native functions for the CLI or a Taro program go in `host`.
use std::{env, process::ExitCode, time::Instant};

use mlua::prelude::*;

mod runtime;

static CLI: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/taro.luauc"));

/// `@native/host`: what Lune 0.10 does not offer. A Taro program reaches it with
/// `(require :@native/host)`.
fn host(lua: &Lua) -> LuaResult<LuaValue> {
    let table = lua.create_table()?;
    table.set(
        "chdir",
        lua.create_function(|_, path: String| {
            env::set_current_dir(path).map_err(LuaError::external)
        })?,
    )?;
    table.set(
        "cwd",
        lua.create_function(|_, ()| {
            let dir = env::current_dir().map_err(LuaError::external)?;
            Ok(dir.to_string_lossy().into_owned())
        })?,
    )?;
    table.set("runner", concat!("taro-runner ", env!("CARGO_PKG_VERSION")))?;
    Ok(LuaValue::Table(table))
}

/// Runs the CLI with the process's arguments. TARO_TRACE prints how long startup took.
async fn run(start: Instant) -> LuaResult<u8> {
    let trace = env::var_os("TARO_TRACE").is_some();
    let runtime = runtime::Runtime::new(env::args().skip(1).collect())?;
    runtime.register("@native/host", host)?;
    if trace {
        eprintln!("runtime ready: {:?}", start.elapsed());
    }
    let code = runtime.run("taro", CLI).await?;
    if trace {
        eprintln!("cli done: {:?}", start.elapsed());
    }
    Ok(code)
}

fn main() -> ExitCode {
    let start = Instant::now();
    match async_io::block_on(run(start)) {
        Ok(code) => ExitCode::from(code),
        Err(error) => {
            eprintln!("{error}");
            ExitCode::FAILURE
        }
    }
}
