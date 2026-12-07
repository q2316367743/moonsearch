///|
/// Errors raised while reading, writing, or inspecting a database.
///
/// Every decoder failure is reported here instead of panicking: a truncated or
/// corrupted file must leave the process alive and the previous database intact.
pub suberror DbError {
  /// The database file does not exist.
  NotFound(String)
  /// The operating system rejected a read or write.
  Io(String)
  /// Another process holds the writer lock.
  Locked(String)
  /// The file ends before a declared structure is complete.
  Truncated
  /// The file is structurally invalid.
  Corrupt(String)
  /// A struct this version cannot interpret.
  UnsupportedVersion(major~ : Int32, minor~ : Int32)
  /// The encoded index would exceed the byte-buffer limit.
  TooLarge(String)
}

///|
/// Human-readable text of a database error.
pub fn DbError::message(self : DbError) -> String {
  match self {
    NotFound(path) => "database does not exist: \{path}"
    Io(message) => message
    Locked(path) =>
      "another process is writing the index at \{path}; try again later"
    Truncated => "database is truncated"
    Corrupt(message) => "database is corrupt: \{message}"
    UnsupportedVersion(major~, minor~) =>
      "database format \{major}.\{minor} is not supported; rebuild the index"
    TooLarge(message) => "database is too large: \{message}"
  }
}

///|
/// Size and kind of one persisted section, shown by `info`.
pub(all) struct DbSectionInfo {
  name : String
  length : Int64
}

///|
/// Header-level information about a database, read without loading the index.
pub(all) struct DbInfo {
  format_major : Int32
  format_minor : Int32
  built_at : Int64
  folder_count : Int32
  file_count : Int32
  root_count : Int32
  name_count : Int32
  trigram_count : Int32
  file_size : Int64
  sections : Array[DbSectionInfo]
}

///|
/// Number of entries described by the header.
pub fn DbInfo::entry_count(self : DbInfo) -> Int32 {
  self.folder_count + self.file_count
}

///|
/// Read a database file and decode the whole index.
///
/// `crc=true` (the default) authenticates every payload byte before decoding
/// without rebuilding derived structures, so a corrupted index fails instead of
/// returning a normal empty result. Pass `crc=false` for the fastest load when
/// the caller has already authenticated the bytes. `verify=true` implies the
/// checksum check and additionally recomputes every derived structure from the
/// restored Store to reject semantic corruption. `budget` can tighten the
/// default Ids/posting decode limits for constrained callers.
pub async fn Index::read_database(
  path : StringView,
  verify~ : Bool = false,
  crc~ : Bool = true,
  budget~ : @ids.IdsDecodeBudget? = None,
  eager~ : RangeFieldSet = RangeFieldSet::all(),
) -> Index raise DbError {
  let bytes = read_database_bytes(path)
  Index::from_bytes(bytes[:], verify~, crc~, budget~, eager~)
}

///|
/// Read the header and section table, or fully verify the index on request.
///
/// Plain `info` answers questions about a multi-hundred-megabyte index without
/// allocating the store. `crc=true` authenticates every payload byte;
/// `verify=true` additionally decodes the whole index and recomputes its derived
/// structures before reporting success.
pub async fn read_database_info(
  path : StringView,
  verify~ : Bool = false,
  crc~ : Bool = false,
) -> DbInfo raise DbError {
  let bytes = read_database_bytes(path)
  DbInfo::from_bytes(bytes[:], verify~, crc~)
}

///|
/// Write the index to `path` with the documented atomic-replace sequence.
///
/// The encoded bytes go to `<path>.tmp.<timestamp>` in the same directory, are
/// synced, and are then renamed over `path`. A writer lock serialises concurrent
/// `index`/`update` processes; readers never take the lock because the rename is
/// atomic. On failure the temporary file is removed and the old database stays
/// in place.
pub async fn Index::write_database(
  self : Index,
  path : StringView,
) -> Unit raise DbError {
  let bytes = self.to_bytes()
  write_database_bytes(path, bytes)
}

///|
/// Read a database file into memory.
async fn read_database_bytes(path : StringView) -> Bytes raise DbError {
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    raise DbError::NotFound("\{path}")
  }
  let file = @fs.open(path, mode=ReadOnly) catch {
    err => raise DbError::Io("cannot open database \{path}: \{err}")
  }
  errdefer file.close()
  let size = file.size() catch {
    err => raise DbError::Io("cannot stat database \{path}: \{err}")
  }
  ensure_database_size(size, path)
  // Read only the size that was checked, then peek one extra byte. A file that
  // grows after the stat is rejected instead of being allocated in full.
  let bytes = file.read_exactly(size.to_int()) catch {
    _ => raise DbError::Truncated
  }
  let has_extra = try {
    ignore(file.peek_exactly(1))
    true
  } catch {
    @io.ReaderError::UnexpectedEof => false
    _ => raise DbError::Io("cannot read database \{path}")
  }
  if has_extra {
    raise DbError::TooLarge(
      "database \{path} grew beyond the 2 GiB byte-buffer limit",
    )
  }
  file.close()
  bytes
}

///|
/// Enforce the byte-buffer limit before reading a database into memory.
fn ensure_database_size(size : Int64, path : StringView) -> Unit raise DbError {
  if size < 0L {
    raise DbError::Io("cannot determine the size of database \{path}")
  }
  if size > DB_MAX_FILE_BYTES {
    raise DbError::TooLarge(
      "database \{path} exceeds the 2 GiB byte-buffer limit",
    )
  }
}

///|
/// Create the database's parent directory when it does not exist yet.
async fn ensure_database_dir(path : StringView) -> Unit raise DbError {
  let parent = database_parent(path)
  match parent {
    Some(dir) =>
      @fs.mkdir(dir, recursive=true, allow_existing=true) catch {
        err => raise DbError::Io("cannot create \{dir}: \{err}")
      }
    None => ()
  }
}

///|
/// Directory portion of a database path, or `None` for a bare file name.
fn database_parent(path : StringView) -> String? {
  match path.rev_find("/") {
    Some(index) =>
      if index == 0 {
        Some("/")
      } else {
        Some(path[:index].to_owned())
      }
    None => None
  }
}

///|
/// Test-only failure stages for the atomic writer. Whitebox tests pass these
/// through the private byte writer so production callers cannot enable them.
const DB_WRITE_FAULT_WRITE : Int32 = 1

///|
const DB_WRITE_FAULT_SYNC : Int32 = 2

///|
const DB_WRITE_FAULT_RENAME : Int32 = 3

///|
/// Write bytes to a same-directory temporary file, sync it, and rename it into
/// place while holding the writer lock.
async fn write_database_bytes(
  path : StringView,
  bytes : Bytes,
  fault~ : Int32 = 0,
) -> Unit raise DbError {
  ensure_database_dir(path)
  let lock_path = "\{path}.lock"
  let lock = @fs.open(lock_path, mode=WriteOnly, create_mode=OpenOrCreate) catch {
    err => raise DbError::Io("cannot open the index lock \{lock_path}: \{err}")
  }
  defer lock.close()
  let acquired = lock.try_lock(Exclusive) catch {
    err => raise DbError::Io("cannot lock \{lock_path}: \{err}")
  }
  if !acquired {
    raise DbError::Locked("\{path}")
  }
  let temporary = "\{path}.tmp.\{@env.now()}"
  let written : Result[Unit, DbError] = try {
    let file = @fs.open(temporary, mode=WriteOnly, create_mode=CreateOrTruncate) catch {
      err =>
        raise DbError::Io(
          "cannot create temporary database \{temporary}: \{err}",
        )
    }
    defer file.close()
    if fault == DB_WRITE_FAULT_WRITE {
      let partial = bytes.length() / 2
      file.write(bytes.exact_view(start=0, end=partial)) catch {
        _ => raise DbError::Io("cannot write temporary database \{temporary}")
      }
      raise DbError::Io("injected temporary database write failure")
    }
    file.write(bytes[:]) catch {
      _ => raise DbError::Io("cannot write temporary database \{temporary}")
    }
    if fault == DB_WRITE_FAULT_SYNC {
      raise DbError::Io("injected temporary database sync failure")
    }
    file.sync() catch {
      err =>
        raise DbError::Io("cannot sync temporary database \{temporary}: \{err}")
    }
    Ok(())
  } catch {
    err => Err(err)
  }
  match written {
    Err(err) => {
      @fs.remove(temporary, allow_missing=true) catch {
        _ => ()
      }
      raise err
    }
    Ok(_) => ()
  }
  if fault == DB_WRITE_FAULT_RENAME {
    @fs.remove(temporary, allow_missing=true) catch {
      _ => ()
    }
    raise DbError::Io("injected database rename failure")
  }
  @fs.rename(temporary, path, replace=true) catch {
    err => {
      @fs.remove(temporary, allow_missing=true) catch {
        _ => ()
      }
      raise DbError::Io("cannot replace database \{path}: \{err}")
    }
  }
}
