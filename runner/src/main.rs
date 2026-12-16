//! Spike: `taro` as one binary. A Luau VM with Lune's libraries runs the Taro CLI from the
//! bytecode that build.rs embeds. Native functions for the CLI or a Taro program go in `host`.
use std::{env, process::ExitCode, time::Instant};

use mlua::prelude::*;

mod runtime;
mod standalone;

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
    // For `taro build --standalone`: a copy of this binary that runs `bytecode`.
    table.set(
        "standalone",
        lua.create_function(|_, (output, bytecode): (String, LuaString)| {
            standalone::write(output.as_ref(), &bytecode.as_bytes()).map_err(LuaError::external)
        })?,
    )?;
    table.set("runner", concat!("taro-runner ", env!("CARGO_PKG_VERSION")))?;
    Ok(LuaValue::Table(table))
}

/// Runs the program appended to this binary, if there is one, or else the CLI, with the
/// process's arguments. A program also gets them as `...`. TARO_TRACE prints how long startup
/// took.
async fn run(start: Instant) -> LuaResult<u8> {
    let trace = env::var_os("TARO_TRACE").is_some();
    let arguments: Vec<String> = env::args().skip(1).collect();
    let program = standalone::program().map_err(LuaError::external)?;
    let runtime = runtime::Runtime::new(arguments.clone())?;
    runtime.register("@native/host", host)?;
    if trace {
        eprintln!("runtime ready: {:?}", start.elapsed());
    }
    let code = match program {
        Some(bytecode) => runtime.run("app", &bytecode, arguments).await?,
        None => runtime.run("taro", CLI, vec![]).await?,
    };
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
