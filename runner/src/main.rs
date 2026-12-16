//! Spike: `taro` as one binary. A Luau VM with Lune's libraries runs the Taro CLI from the
//! bytecode that build.rs embeds. Native functions for the CLI or a Taro program go in `host`.
use std::{
    env,
    ffi::{CString, c_int},
    process::ExitCode,
    time::Instant,
};

use mlua::{Compiler, ffi, prelude::*};

mod repl;
mod runtime;
mod standalone;

static CLI: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/taro.luauc"));

/// Whether Luau source asks for native code: `--!native` among the directives that start it,
/// or a function marked `@native`. A `@native` in a string or comment also counts, which only
/// compiles more than was asked.
fn asks_for_native(source: &[u8]) -> bool {
    let source = String::from_utf8_lossy(source);
    let directive = source
        .lines()
        .take_while(|line| line.starts_with("--!"))
        .any(|line| line.trim_end() == "--!native");
    directive || source.contains("@native")
}

/// `host.load(source, {debugName, environment, native})`: `luau.load` for a program's code.
/// Lune's version leaves a chunk that has its own globals slow: the VM stops trusting
/// builtins such as `math.floor`, and Lune turns native code off for it. Here the chunk gets
/// its globals the way Luau means a script to: they are the globals of the thread that loads
/// it, marked safe, so that a global read is resolved once, at load, to what `environment`
/// holds. The chunk is compiled to native code when `native` is true or, without it, when
/// the source asks.
fn load(lua: &Lua, (source, options): (LuaString, LuaTable)) -> LuaResult<LuaFunction> {
    let name: Option<String> = options.get("debugName")?;
    let name = CString::new(name.unwrap_or_else(|| "host.load(...)".to_string()))
        .map_err(LuaError::external)?;
    let custom: Option<LuaTable> = options.get("environment")?;
    let source = source.as_bytes();
    let native = match options.get::<Option<bool>>("native")? {
        Some(native) => native,
        None => asks_for_native(&source),
    };

    let globals = lua.globals();
    let environment = lua.create_table()?;
    for pair in globals.pairs::<LuaValue, LuaValue>() {
        let (key, value) = pair?;
        environment.raw_set(key, value)?;
    }
    environment.set_metatable(globals.metatable())?;
    // A read such as `state.count` through a safe global is also resolved once, at load,
    // which is wrong for a table that changes: `_G`, and whatever `environment` adds, such
    // as the REPL's bindings. Naming them to the compiler keeps their fields read each time.
    let mut mutable = vec!["_G".to_string()];
    if let Some(custom) = custom {
        for pair in custom.pairs::<LuaValue, LuaValue>() {
            let (key, value) = pair?;
            if let LuaValue::String(key) = &key {
                mutable.push(key.to_string_lossy());
            }
            environment.raw_set(key, value)?;
        }
    }
    environment.set_safeenv(true);
    // Luau bytecode starts with a version byte below '\n'; anything else is source.
    let bytecode = match source.first() {
        Some(byte) if *byte < b'\n' => source.to_vec(),
        _ => Compiler::new()
            .set_mutable_globals(mutable)
            .compile(&*source)?,
    };

    // mlua loads a chunk on the calling thread and then swaps in the environment, which
    // leaves global reads resolved against the thread's globals: a chunk would get Lune's
    // `require` where `environment` has another. So load on a new thread whose globals are
    // the environment.
    let (loaded, value): (bool, LuaValue) = unsafe {
        lua.exec_raw(environment, |state| {
            let thread = ffi::lua_newthread(state);
            ffi::lua_pushvalue(state, 1);
            ffi::lua_xmove(state, thread, 1);
            ffi::lua_replace(thread, ffi::LUA_GLOBALSINDEX);
            let status = ffi::luau_load(
                thread,
                name.as_ptr(),
                bytecode.as_ptr().cast(),
                bytecode.len(),
                0,
            );
            if status == 0 && native && ffi::luau_codegen_supported() != 0 {
                ffi::luau_codegen_compile(thread, -1);
            }
            // The function, or the message of a failed load, replaces the environment.
            ffi::lua_xmove(thread, state, 1);
            ffi::lua_replace(state, 1);
            ffi::lua_pushboolean(state, c_int::from(status == 0));
            ffi::lua_replace(state, 2);
            ffi::lua_insert(state, 1);
        })?
    };
    match value {
        LuaValue::Function(function) if loaded => Ok(function),
        other => Err(LuaError::runtime(other.to_string()?)),
    }
}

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
    table.set("load", lua.create_function(load)?)?;
    // For the REPL: `terminal()` says whether a person is typing, and `readline(prompt)`
    // gives the line they edit, or nil and "interrupt" for Ctrl-C or "end" for Ctrl-D.
    table.set(
        "terminal",
        lua.create_function(|_, ()| Ok(repl::terminal()))?,
    )?;
    table.set(
        "readline",
        lua.create_async_function(|_, prompt: String| async move {
            match repl::read(prompt).await {
                repl::Line::Text(text) => Ok((Some(text), None)),
                repl::Line::Interrupted => Ok((None, Some("interrupt"))),
                repl::Line::End => Ok((None, Some("end"))),
                repl::Line::Failed(message) => Err(LuaError::runtime(message)),
            }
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
