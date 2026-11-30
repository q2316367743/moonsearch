///|
/// Minimal embedding example for the `q2316367743/moonsearch/src` facade.
///
/// The loop is: build a tiny in-memory `Store`, persist it as an MSDB
/// database, reopen that database through the public loader, compile a query
/// with `parse`, evaluate it with `exec_scan`, and print the matching paths.
/// Every symbol below is re-exported by `q2316367743/moonsearch/src`.
async fn main {
  // Keep the demo database outside the repository; the whole directory is
  // removed again at the end of the run.
  let directory = @fs.tmpdir(prefix="moonsearch-embed") catch {
    _ => return println("cannot create a temporary directory")
  }
  let database = "\{directory}/embed-demo.msdb"
  // 1. Build: two files under `/demo`, one of them in a subfolder.
  let builder = @moonsearch.Builder::new()
  let built = try {
    let root = builder.add_root(b"/demo", false, 0L)
    let docs = builder.add_folder(root, b"docs", 0L)
    builder.add_file(root, b"README.md", 512L, 0L) |> ignore
    builder.add_file(docs, b"note.md", 4096L, 0L) |> ignore
    builder.set_child_counts(root, 1U, 1U)
    builder.set_child_counts(docs, 1U, 0U)
    builder.set_root_stats(0, 2U, 1U, 4608L)
    Ok(builder.finish(built_at=0L))
  } catch {
    err => Err(err.message())
  }
  let index = match built {
    Ok(store) => @moonsearch.Index::build(store)
    Err(message) => return println("build failed: \{message}")
  }
  // 2. Persist, then reopen the file as an ordinary database consumer would.
  index.write_database(database) catch {
    err => return println("write failed: \{err.message()}")
  }
  let loaded = @moonsearch.Index::read_database(database, verify=true) catch {
    err => return println("load failed: \{err.message()}")
  }
  // 3. Compile one query and execute it against the loaded store.
  let query = @moonsearch.parse("ext:md size:>1kb") catch {
    err => return println("query failed: \{err.message()}")
  }
  let hits = @moonsearch.exec_scan(loaded.store(), query)
  println("query: ext:md size:>1kb -> \{hits.length()} hit(s)")
  for hit in hits {
    println(@utf8.decode_lossy(loaded.store().entry_path(hit)))
  }
  @fs.remove(directory, recursive=true) catch {
    _ => ()
  }
}
