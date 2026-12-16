//! A Luau VM with Lune's libraries and scheduler, as `lune::Runtime` sets one up, but owned
//! here: the VM is public, so the runner can add its own modules and globals. build.rs
//! includes this file too.
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

use lune_utils::{
    fmt::ErrorComponents,
    process::{ProcessArgs, ProcessEnv, ProcessJitEnablement},
};
use mlua::prelude::*;
use mlua_luau_scheduler::{Functions, Scheduler};

/// The Lune version whose libraries these are, as `_VERSION` reports it.
const LUNE_VERSION: &str = "0.10.4";

pub struct Runtime {
    pub lua: Lua,
    scheduler: Scheduler,
}

impl Runtime {
    /// A VM whose `process.args` are `args`.
    pub fn new(args: Vec<String>) -> LuaResult<Self> {
        let lua = Lua::new();
        let scheduler = Scheduler::new(lua.clone());
        let functions = Functions::new(lua.clone())?;

        // The scheduler's own resume and wrap, as in Lune.
        let coroutine = lua.globals().get::<LuaTable>("coroutine")?;
        coroutine.set("resume", functions.resume.clone())?;
        coroutine.set("wrap", functions.wrap.clone())?;

        lune_std::set_global_version(&lua, LUNE_VERSION);
        lune_std::inject_globals(lua.clone())?;
        lua.sandbox(true)?;
        // Sandboxing makes _G read-only, so it is set again.
        let globals = lune_std::LuneStandardGlobal::GTable;
        lua.globals()
            .set(globals.name(), globals.create(lua.clone())?)?;

        lua.set_app_data(args.into_iter().collect::<ProcessArgs>());
        lua.set_app_data(ProcessEnv::current());
        lua.set_app_data(ProcessJitEnablement::default());
        lune_std::inject_std(lua.clone())?;
        // Native code generation is off, as in Lune without --jit: compiling every function
        // at load costs about 40 ms of startup.
        lua.enable_jit(false);

        Ok(Self { lua, scheduler })
    }

    /// Makes `require(name)` return the value `make` builds.
    pub fn register(
        &self,
        name: &str,
        make: impl FnOnce(&Lua) -> LuaResult<LuaValue>,
    ) -> LuaResult<()> {
        self.lua.register_module(name, make(&self.lua)?)
    }

    /// Runs Luau source or bytecode to completion, with every task it spawns, and returns the
    /// exit code: the one the program set, or 1 if a thread raised an error. The chunk gets
    /// `arguments` as its `...`.
    pub async fn run(&self, name: &str, chunk: &[u8], arguments: Vec<String>) -> LuaResult<u8> {
        let errored = Arc::new(AtomicBool::new(false));
        let flag = Arc::clone(&errored);
        self.scheduler.set_error_callback(move |error| {
            flag.store(true, Ordering::SeqCst);
            eprintln!("{}", ErrorComponents::from(error));
        });
        let main = self.lua.load(chunk).set_name(format!("={name}"));
        self.scheduler
            .push_thread_back(main, mlua::Variadic::from_iter(arguments))?;
        self.scheduler.run().await;
        Ok(self
            .scheduler
            .get_exit_code()
            .unwrap_or(u8::from(errored.load(Ordering::SeqCst))))
    }
}
