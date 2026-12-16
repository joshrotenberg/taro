//! Bundles cli.luau with its modules and libraries, and compiles the bundle to Luau bytecode
//! for main.rs to embed. Both steps run in the runner's own runtime.
use std::{env, path::PathBuf};

#[path = "src/runtime.rs"]
#[allow(dead_code)]
mod runtime;

const BUNDLE: &str = "scripts/bundle.luau";

const COMPILE: &str = r#"
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local source, output = process.args[1], process.args[2]
fs.writeFile(output, luau.compile(fs.readFile(source), { optimizationLevel = 1, debugLevel = 1 }))
"#;

fn main() {
    let root = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap())
        .parent()
        .unwrap()
        .to_path_buf();
    for path in ["cli.luau", "src", "lib", BUNDLE] {
        println!("cargo:rerun-if-changed={}", root.join(path).display());
    }
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    // With forward slashes, which the bundle script splits paths on; Windows accepts them.
    let path = |name: &str| out.join(name).to_str().unwrap().replace('\\', "/");
    let (bundle, bytecode) = (path("taro.luau"), path("taro.luauc"));

    // The bundle script reads cli.luau, src/ and lib/ relative to the repository root.
    env::set_current_dir(&root).unwrap();
    let script = std::fs::read(BUNDLE).unwrap();
    async_io::block_on(async {
        let bundler = runtime::Runtime::new(vec![bundle.clone()]).unwrap();
        assert_eq!(
            bundler.run("bundle", &script, vec![]).await.unwrap(),
            0,
            "{BUNDLE} failed"
        );

        let compiler = runtime::Runtime::new(vec![bundle, bytecode]).unwrap();
        assert_eq!(
            compiler
                .run("compile", COMPILE.as_bytes(), vec![])
                .await
                .unwrap(),
            0,
            "compiling the bundle failed"
        );
    });
}
