//! Standalone programs, after `lune build`: a copy of this binary with a program's bytecode
//! appended. The file ends with the bytecode, its length as eight little-endian bytes, and
//! MAGIC, so startup reads 16 bytes to tell, not the whole file as Lune does.
use std::{
    env, fs,
    io::{self, Read, Seek, SeekFrom},
    path::Path,
};

const MAGIC: &[u8; 8] = b"TAROAPP\x01";
const TRAILER: u64 = 16;

/// The length of the bytecode appended to `file`, if any, and the file's whole length.
fn appended(file: &mut fs::File) -> io::Result<(Option<u64>, u64)> {
    let total = file.metadata()?.len();
    if total < TRAILER {
        return Ok((None, total));
    }
    let mut trailer = [0u8; TRAILER as usize];
    file.seek(SeekFrom::Start(total - TRAILER))?;
    file.read_exact(&mut trailer)?;
    let length = u64::from_le_bytes(trailer[..8].try_into().unwrap());
    if &trailer[8..] != MAGIC || length > total - TRAILER {
        return Ok((None, total));
    }
    Ok((Some(length), total))
}

/// The program appended to the running binary, or None for a plain `taro`.
pub fn program() -> io::Result<Option<Vec<u8>>> {
    let mut file = fs::File::open(env::current_exe()?)?;
    let (Some(length), total) = appended(&mut file)? else {
        return Ok(None);
    };
    let mut bytecode = vec![0u8; length as usize];
    file.seek(SeekFrom::Start(total - TRAILER - length))?;
    file.read_exact(&mut bytecode)?;
    Ok(Some(bytecode))
}

/// Writes `output`: the running binary, without any program of its own, then `bytecode`.
pub fn write(output: &Path, bytecode: &[u8]) -> io::Result<()> {
    let mut file = fs::File::open(env::current_exe()?)?;
    let (length, total) = appended(&mut file)?;
    let runner = total - length.map_or(0, |length| length + TRAILER);
    let mut binary = vec![0u8; runner as usize];
    file.seek(SeekFrom::Start(0))?;
    file.read_exact(&mut binary)?;
    binary.extend_from_slice(bytecode);
    binary.extend_from_slice(&(bytecode.len() as u64).to_le_bytes());
    binary.extend_from_slice(MAGIC);
    fs::write(output, binary)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(output, fs::Permissions::from_mode(0o755))?;
    }
    Ok(())
}
