///|
/// One numeric field that is indexed as a sorted `(value, id)` array.
///
/// These are the fields whose values rarely repeat and whose queries are range
/// or equality comparisons. Extensions, kinds, and other low-cardinality fields
/// belong to `Dict` instead: one bitmap per value there, one sorted array here.
pub(all) enum RangeField {
  /// File size in bytes, or summed subtree size for a folder.
  Size
  /// Modification time in Unix seconds.
  MTime
  /// Folder depth: roots are 0, their direct children 1.
  Depth
  /// Direct child count, folders only.
  ChildCount
  /// Parent folder id, a high-cardinality equality field.
  Parent
  /// Direct child file count, folders only; optional range field.
  ChildFileCount
  /// Direct child folder count, folders only; optional range field.
  ChildFolderCount
}

///|
/// Stable name used by `--fast-fields`, stats, and `--explain`.
pub fn RangeField::name(self : RangeField) -> String {
  match self {
    Size => "size"
    MTime => "mtime"
    Depth => "depth"
    ChildCount => "childcount"
    Parent => "parent"
    ChildFileCount => "childfilecount"
    ChildFolderCount => "childfoldercount"
  }
}

///|
/// Every range field, in build and persistence order.
pub fn RangeField::all() -> Array[RangeField] {
  [Size, MTime, Depth, ChildCount, Parent, ChildFileCount, ChildFolderCount]
}

///|
/// The five fields every persisted index always contains.
pub fn RangeField::core() -> Array[RangeField] {
  [Size, MTime, Depth, ChildCount, Parent]
}

///|
/// Whether the field is part of the default persisted core.
pub fn RangeField::is_core(self : RangeField) -> Bool {
  match self {
    Size | MTime | Depth | ChildCount | Parent => true
    ChildFileCount | ChildFolderCount => false
  }
}

///|
/// Resolve a field name. `dm` is accepted as an alias of `mtime` and
/// `children` as an alias of `childcount`; matching folds ASCII case.
pub fn RangeField::from_name(name : StringView) -> RangeField? {
  let folded = @util.ascii_fold(@utf8.encode(name))
  if @util.eq_bytes(folded[:], b"size"[:], false) {
    Some(Size)
  } else if @util.eq_bytes(folded[:], b"mtime"[:], false) ||
    @util.eq_bytes(folded[:], b"dm"[:], false) {
    Some(MTime)
  } else if @util.eq_bytes(folded[:], b"depth"[:], false) {
    Some(Depth)
  } else if @util.eq_bytes(folded[:], b"childcount"[:], false) ||
    @util.eq_bytes(folded[:], b"children"[:], false) {
    Some(ChildCount)
  } else if @util.eq_bytes(folded[:], b"parent"[:], false) {
    Some(Parent)
  } else if @util.eq_bytes(folded[:], b"childfilecount"[:], false) {
    Some(ChildFileCount)
  } else if @util.eq_bytes(folded[:], b"childfoldercount"[:], false) {
    Some(ChildFolderCount)
  } else {
    None
  }
}

///|
/// The bit that represents one field in a `RangeFieldSet`.
fn range_field_bit(field : RangeField) -> UInt32 {
  match field {
    Size => 0x01U
    MTime => 0x02U
    Depth => 0x04U
    ChildCount => 0x08U
    Parent => 0x10U
    ChildFileCount => 0x20U
    ChildFolderCount => 0x40U
  }
}

///|
/// Stable dense position of a range field, used for persisted payload slots.
fn range_field_position(field : RangeField) -> Int32 {
  match field {
    Size => 0
    MTime => 1
    Depth => 2
    ChildCount => 3
    Parent => 4
    ChildFileCount => 5
    ChildFolderCount => 6
  }
}

///|
/// A small set of `RangeField` values.
///
/// `--fast-fields` selects the fields decoded eagerly from a database. The five
/// core fields are always persisted; the two optional child-count fields are
/// built only when selected. Unselected persisted fields decode on first use.
pub struct RangeFieldSet {
  priv bits : UInt32
}

///|
/// The empty selection.
pub fn RangeFieldSet::empty() -> RangeFieldSet {
  { bits: 0U, }
}

///|
/// Every field. This is the library default; the CLI default is `size,mtime`.
pub fn RangeFieldSet::all() -> RangeFieldSet {
  { bits: 0x7FU, }
}

///|
/// The five fields always built and persisted.
pub fn RangeFieldSet::core() -> RangeFieldSet {
  { bits: 0x1FU, }
}

///|
/// The CLI default selection for eager decoding.
pub fn RangeFieldSet::default() -> RangeFieldSet {
  { bits: 0x03U, }
}

///|
/// A selection containing one field.
pub fn RangeFieldSet::single(field : RangeField) -> RangeFieldSet {
  { bits: range_field_bit(field), }
}

///|
/// Build a selection from a list of fields.
pub fn RangeFieldSet::of(fields : Array[RangeField]) -> RangeFieldSet {
  let mut bits = 0U
  for field in fields {
    bits = bits | range_field_bit(field)
  }
  { bits, }
}

///|
/// Whether the field is selected.
pub fn RangeFieldSet::contains(
  self : RangeFieldSet,
  field : RangeField,
) -> Bool {
  (self.bits & range_field_bit(field)) != 0U
}

///|
/// Union of two selections.
pub fn RangeFieldSet::union(
  self : RangeFieldSet,
  other : RangeFieldSet,
) -> RangeFieldSet {
  { bits: self.bits | other.bits, }
}

///|
/// Whether no field is selected.
pub fn RangeFieldSet::is_empty(self : RangeFieldSet) -> Bool {
  self.bits == 0U
}

///|
/// Number of selected fields.
pub fn RangeFieldSet::size(self : RangeFieldSet) -> Int32 {
  let mut count = 0
  for field in RangeField::all() {
    if self.contains(field) {
      count = count + 1
    }
  }
  count
}

///|
/// Comma-separated names in `RangeField::all` order, e.g. `size,mtime`.
pub fn RangeFieldSet::describe(self : RangeFieldSet) -> String {
  let names : Array[String] = []
  for field in RangeField::all() {
    if self.contains(field) {
      names.push(field.name())
    }
  }
  names.join(",")
}

///|
/// Parse a comma-separated field list such as `size,mtime`.
///
/// Spaces around names are ignored, an empty list selects nothing, and an
/// unknown name is an error the CLI can print verbatim.
pub fn RangeFieldSet::parse(text : StringView) -> Result[RangeFieldSet, String] {
  let mut set = RangeFieldSet::empty()
  let trimmed = text.trim()
  if trimmed.is_empty() {
    return Ok(set)
  }
  for part in trimmed.split(",") {
    let name = part.trim()
    if name.is_empty() {
      return Err(
        "empty range field; expected size, mtime, depth, childcount, parent, childfilecount, or childfoldercount",
      )
    }
    match RangeField::from_name(name) {
      Some(field) => set = set.union(RangeFieldSet::single(field))
      None =>
        return Err(
          "unknown range field '\{name}'; expected size, mtime, depth, childcount, parent, childfilecount, or childfoldercount",
        )
    }
  }
  Ok(set)
}

///|
/// A numeric field stored as two parallel arrays sorted by `(value, id)`.
///
/// The arrays are the whole index: `values[i]` is the field value of entry
/// `ids[i]`, ascending by value and then by id, so equal values form a
/// contiguous run with ascending ids. A query is two binary searches plus a
/// slice, never a walk over the entries.
///
/// `total` is the index-wide entry count and only drives the `Ids` shape
/// decision: a range that covers a large share of the index becomes a bitmap,
/// while a narrow range stays a sorted array. It does not limit the ids.
pub struct RangeIndex {
  priv values : Array[Int64]
  priv ids : Array[Int32]
  priv total : Int32
}

///|
/// An index with no entries.
pub fn RangeIndex::empty() -> RangeIndex {
  { values: [], ids: [], total: 0, }
}

///|
/// Build an index from `(value, id)` pairs.
///
/// Pairs are copied, then sorted by value and, for equal values, by id. The
/// input order is irrelevant and duplicate ids are kept as given: callers pass
/// each entry once.
pub fn RangeIndex::build(
  entries : Array[(Int64, Int32)],
  total~ : Int32 = 0,
) -> RangeIndex {
  let sorted = entries.copy()
  sorted.sort_by(fn(left, right) {
    let value_order = if left.0 < right.0 {
      -1
    } else if left.0 > right.0 {
      1
    } else {
      0
    }
    if value_order != 0 {
      value_order
    } else {
      left.1 - right.1
    }
  })
  let values : Array[Int64] = []
  let ids : Array[Int32] = []
  for pair in sorted {
    values.push(pair.0)
    ids.push(pair.1)
  }
  { values, ids, total, }
}

///|
/// Wrap two arrays the caller already sorted by `(value, id)`.
///
/// Only the counting-sort builder uses this: its buckets are emitted in parent
/// id order with ids appended in input order, which is exactly the invariant.
fn range_index_partitioned(
  values : Array[Int64],
  ids : Array[Int32],
  total : Int32,
) -> RangeIndex {
  { values, ids, total, }
}

///|
/// Wrap two arrays that a database loader already validated.
///
/// The caller must preserve the `(value, id)` ascending invariant and keep every
/// id below `total`; `RangeIndex::build` remains the normal producer.
pub fn RangeIndex::restore(
  values~ : Array[Int64],
  ids~ : Array[Int32],
  total~ : Int32,
) -> RangeIndex {
  { values, ids, total, }
}

///|
/// Number of entries in the index.
pub fn RangeIndex::len(self : RangeIndex) -> Int32 {
  self.values.length()
}

///|
/// Whether the index has no entries.
pub fn RangeIndex::is_empty(self : RangeIndex) -> Bool {
  self.values.length() == 0
}

///|
/// The value at a sorted position, or `None` when out of range.
pub fn RangeIndex::value_at(self : RangeIndex, position : Int32) -> Int64? {
  if position < 0 || position >= self.values.length() {
    None
  } else {
    Some(self.values[position])
  }
}

///|
/// The entry id at a sorted position, or `None` when out of range.
pub fn RangeIndex::id_at(self : RangeIndex, position : Int32) -> Int32? {
  if position < 0 || position >= self.ids.length() {
    None
  } else {
    Some(self.ids[position])
  }
}

///|
/// Values in ascending `(value, id)` order, for diagnostics and tests.
pub fn RangeIndex::values(self : RangeIndex) -> ArrayView[Int64] {
  self.values
}

///|
/// Ids in ascending `(value, id)` order, for diagnostics and tests.
pub fn RangeIndex::ids(self : RangeIndex) -> ArrayView[Int32] {
  self.ids
}

///|
/// First position whose value is `>= value`.
///
/// This is the lower edge of a half-open range. The result is in
/// `0 ..= len`, so callers can slice without a separate bounds check.
pub fn RangeIndex::lower_bound(self : RangeIndex, value : Int64) -> Int32 {
  let mut low = 0
  let mut high = self.values.length()
  while low < high {
    let middle = (low + high) / 2
    if self.values[middle] < value {
      low = middle + 1
    } else {
      high = middle
    }
  }
  low
}

///|
/// First position whose value is `> value`.
///
/// This is the upper edge of a half-open range and the end of the run of
/// entries equal to `value`.
pub fn RangeIndex::upper_bound(self : RangeIndex, value : Int64) -> Int32 {
  let mut low = 0
  let mut high = self.values.length()
  while low < high {
    let middle = (low + high) / 2
    if self.values[middle] <= value {
      low = middle + 1
    } else {
      high = middle
    }
  }
  low
}

///|
/// Ids in the positions `[start, end)`.
///
/// The slice is sorted by value, not by id, so the result is canonicalized:
/// ids come back ascending exactly as `Ids` requires. Out-of-range positions
/// are clamped, which lets every range operator reuse this one function.
pub fn RangeIndex::slice(
  self : RangeIndex,
  start : Int32,
  end : Int32,
) -> @ids.Ids {
  let length = self.values.length()
  let lo = if start < 0 { 0 } else if start > length { length } else { start }
  let hi = if end < 0 { 0 } else if end > length { length } else { end }
  if lo >= hi {
    return @ids.Ids::empty()
  }
  let ids : Array[Int32] = []
  for position in lo..<hi {
    ids.push(self.ids[position])
  }
  @ids.Ids::from_sorted(ids, total=self.total)
}

///|
/// Ids whose value is in the half-open interval `[lo, hi)`.
///
/// An empty or inverted interval selects nothing. This is the form `size:a..b`
/// and `dm:a..b` compile to.
pub fn RangeIndex::range(self : RangeIndex, lo : Int64, hi : Int64) -> @ids.Ids {
  if lo >= hi {
    return @ids.Ids::empty()
  }
  self.slice(self.lower_bound(lo), self.lower_bound(hi))
}

///|
/// Ids whose value equals `value`.
///
/// Every entry in the run of equal values is returned; duplicate values are the
/// common case (many files share a size or a date).
pub fn RangeIndex::equal(self : RangeIndex, value : Int64) -> @ids.Ids {
  self.slice(self.lower_bound(value), self.upper_bound(value))
}

///|
/// Ids whose value is `>= value`.
pub fn RangeIndex::at_least(self : RangeIndex, value : Int64) -> @ids.Ids {
  self.slice(self.lower_bound(value), self.values.length())
}

///|
/// Ids whose value is `> value`.
pub fn RangeIndex::greater_than(self : RangeIndex, value : Int64) -> @ids.Ids {
  self.slice(self.upper_bound(value), self.values.length())
}

///|
/// Ids whose value is `<= value`.
pub fn RangeIndex::at_most(self : RangeIndex, value : Int64) -> @ids.Ids {
  self.slice(0, self.upper_bound(value))
}

///|
/// Ids whose value is `< value`.
pub fn RangeIndex::less_than(self : RangeIndex, value : Int64) -> @ids.Ids {
  self.slice(0, self.lower_bound(value))
}

///|
/// Folder paths in ascending byte order, paired with their folder ids.
///
/// `parent:` names a directory by path while the parent range index stores
/// folder ids, so this table is the translation. It is built together with the
/// parent index, and only then: it duplicates path bytes that the name pool
/// already holds.
priv struct ParentPaths {
  paths : Array[Bytes]
  ids : Array[Int32]
}

///|
/// Install a path table already validated by the database loader.
fn ParentPaths::restore(
  paths~ : Array[Bytes],
  ids~ : Array[Int32],
) -> ParentPaths {
  { paths, ids, }
}

///|
/// Encode the sorted path-to-folder table for the PARENT_PATHS section.
///
/// Paths are sorted, so each record stores only the suffix that differs from
/// its predecessor plus an explicit two-byte prefix length. This removes the
/// repeated absolute-prefix bytes from the nested directory tree without
/// changing the `(path, id)` order that `parent:` relies on.
fn ParentPaths::to_bytes(self : ParentPaths) -> Bytes raise DbError {
  let buffer = @buffer.Buffer()
  buffer.write_uint_le(self.paths.length().reinterpret_as_uint())
  let mut total_bytes = 0L
  let mut previous = b""[:]
  for position in 0..<self.paths.length() {
    let path = self.paths[position]
    if path.length() == 0 || path.length() > @core.MAX_NAME_LEN {
      raise DbError::Corrupt("parent path length is out of range")
    }
    total_bytes = total_bytes + path.length().to_int64()
    if total_bytes > DB_MAX_NAME_BYTES {
      raise DbError::TooLarge("parent paths exceed the size limit")
    }
    let prefix = common_prefix(previous, path[:])
    let suffix = path.length() - prefix
    buffer.write_uint16_le(prefix.to_uint16())
    buffer.write_uint16_le(suffix.to_uint16())
    buffer.write_bytesview(path.exact_view(start=prefix, end=path.length()))
    buffer.write_uint_le(self.ids[position].reinterpret_as_uint())
    previous = path[:]
  }
  buffer.to_bytes()
}

///|
/// Build the path-to-folder table.
///
/// A path is not necessarily unique: with `--allow-nested-roots` the nested
/// subtree is indexed once under its outer root and once as a root of its own,
/// so the same folder path owns two id spaces. The table keeps every pair,
/// sorted by `(path, id)`; `lookup` returns the lowest id and `parent_ids`
/// unions every id, which is what makes `parent:` match both copies. The id
/// tie-break also keeps the order deterministic for a hand-built store.
fn build_parent_paths(store : @core.Store) -> ParentPaths {
  let pairs : Array[(Bytes, Int32)] = []
  for id in 0..<store.folder_count() {
    pairs.push((store.folder_path(id), id))
  }
  pairs.sort_by(fn(left, right) {
    let order = left.0[:].lexical_compare(right.0[:])
    if order != 0 {
      order
    } else {
      left.1 - right.1
    }
  })
  let paths : Array[Bytes] = []
  let ids : Array[Int32] = []
  for pair in pairs {
    paths.push(pair.0)
    ids.push(pair.1)
  }
  { paths, ids, }
}

///|
/// Half-open positions of every folder whose path equals `path`.
fn ParentPaths::equal_range(
  self : ParentPaths,
  path : BytesView,
) -> (Int32, Int32) {
  let mut low = 0
  let mut high = self.paths.length()
  while low < high {
    let middle = (low + high) / 2
    let order = self.paths[middle][:].lexical_compare(path)
    if order < 0 {
      low = middle + 1
    } else {
      high = middle
    }
  }
  let start = low
  let mut upper = self.paths.length()
  while low < upper {
    let middle = (low + upper) / 2
    let order = self.paths[middle][:].lexical_compare(path)
    if order <= 0 {
      low = middle + 1
    } else {
      upper = middle
    }
  }
  (start, low)
}

///|
/// Lowest folder id of an exact path, or `None` when no folder has that path.
///
/// Nested roots can store the same path more than once. This lookup keeps the
/// historical single-id answer with the stable `(path, id)` tie-break; use
/// `Ranges::parent_ids` when every copy must be selected.
fn ParentPaths::lookup(self : ParentPaths, path : BytesView) -> Int32? {
  let (start, end) = self.equal_range(path)
  if start < end {
    Some(self.ids[start])
  } else {
    None
  }
}

///|
/// The range indexes of one store.
///
/// A freshly built index materializes the fields selected by `eager`; core
/// fields omitted there can still be derived from the store on first use. A
/// database-restored index never takes that fallback: selected fields are
/// decoded immediately and every other persisted field owns its encoded slice
/// until first use. Optional child-count fields that were not persisted remain
/// unavailable and the query compiler degrades them to a scan.
pub struct Ranges {
  priv store : @core.Store
  priv total : Int32
  priv eager : RangeFieldSet
  priv mut size_index : RangeIndex?
  priv mut mtime_index : RangeIndex?
  priv mut depth_index : RangeIndex?
  priv mut child_count_index : RangeIndex?
  priv mut parent_index : RangeIndex?
  priv mut child_file_count_index : RangeIndex?
  priv mut child_folder_count_index : RangeIndex?
  priv mut parent_paths : ParentPaths?
  priv persisted_ranges : Array[Bytes?]?
  priv mut store_builds : Int32
  priv mut db_decodes : Int32
}

///|
/// Build the range indexes for a finished store.
///
/// `eager` defaults to every field, which is what tests and library callers
/// want. `Index::build` unions it with the five core fields before calling this
/// constructor; omitted optional fields remain unavailable.
pub fn Ranges::build(
  store : @core.Store,
  eager~ : RangeFieldSet = RangeFieldSet::all(),
) -> Ranges {
  let total = store.entry_count()
  let size_index = if eager.contains(Size) {
    Some(build_size(store, total))
  } else {
    None
  }
  let mtime_index = if eager.contains(MTime) {
    Some(build_mtime(store, total))
  } else {
    None
  }
  let depth_index = if eager.contains(Depth) {
    Some(build_depth(store, total))
  } else {
    None
  }
  let child_count_index = if eager.contains(ChildCount) {
    Some(build_child_count(store, total))
  } else {
    None
  }
  let parent_index = if eager.contains(Parent) {
    Some(build_parent(store, total))
  } else {
    None
  }
  let child_file_count_index = if eager.contains(ChildFileCount) {
    Some(build_child_file_count(store, total))
  } else {
    None
  }
  let child_folder_count_index = if eager.contains(ChildFolderCount) {
    Some(build_child_folder_count(store, total))
  } else {
    None
  }
  let parent_paths = if parent_index is Some(_) {
    Some(build_parent_paths(store))
  } else {
    None
  }
  {
    store,
    total,
    eager,
    size_index,
    mtime_index,
    depth_index,
    child_count_index,
    parent_index,
    child_file_count_index,
    child_folder_count_index,
    parent_paths,
    persisted_ranges: None,
    store_builds: 0,
    db_decodes: 0,
  }
}

///|
/// Build the size index over files and folders.
fn build_size(store : @core.Store, total : Int32) -> RangeIndex {
  let entries : Array[(Int64, Int32)] = []
  let folder_count = store.folder_count()
  for id in 0..<folder_count {
    match store.folder(id) {
      Some(folder) => entries.push((folder.size(), id))
      None => ()
    }
  }
  for id in 0..<store.file_count() {
    match store.file(id) {
      Some(file) => entries.push((file.size(), folder_count + id))
      None => ()
    }
  }
  RangeIndex::build(entries, total~)
}

///|
/// Build the modification-time index over files and folders.
fn build_mtime(store : @core.Store, total : Int32) -> RangeIndex {
  let entries : Array[(Int64, Int32)] = []
  let folder_count = store.folder_count()
  for id in 0..<folder_count {
    match store.folder(id) {
      Some(folder) => entries.push((folder.mtime(), id))
      None => ()
    }
  }
  for id in 0..<store.file_count() {
    match store.file(id) {
      Some(file) => entries.push((file.mtime(), folder_count + id))
      None => ()
    }
  }
  RangeIndex::build(entries, total~)
}

///|
/// Build the depth index over files and folders.
///
/// Folder depth is memoized in one upward pass; files take their parent's depth
/// plus one. This reproduces `entry_depth` in the scan engine without walking
/// the parent chain once per entry.
fn build_depth(store : @core.Store, total : Int32) -> RangeIndex {
  let folder_count = store.folder_count()
  let depths : Array[Int32] = Array::makei(folder_count, fn(_) { -1 })
  for id in 0..<folder_count {
    ignore(resolve_folder_depth(store, depths, id, folder_count))
  }
  let entries : Array[(Int64, Int32)] = []
  for id in 0..<folder_count {
    entries.push((depths[id].to_int64(), id))
  }
  for id in 0..<store.file_count() {
    let depth = match store.file(id) {
      Some(file) => {
        let parent = file.parent()
        if parent >= 0 && parent < folder_count {
          depths[parent] + 1
        } else {
          0
        }
      }
      None => 0
    }
    entries.push((depth.to_int64(), folder_count + id))
  }
  RangeIndex::build(entries, total~)
}

///|
/// Fill in the depth of `id` and every ancestor that is not resolved yet.
///
/// The stack keeps the walk iterative. A chain longer than the folder count can
/// only come from a corrupted parent cycle; it is cut off and treated as a root
/// instead of looping forever. For a well-formed store this is exact.
fn resolve_folder_depth(
  store : @core.Store,
  depths : Array[Int32],
  id : Int32,
  folder_count : Int32,
) -> Int32 {
  if id < 0 || id >= folder_count {
    return -1
  }
  if depths[id] >= 0 {
    return depths[id]
  }
  let chain : Array[Int32] = []
  let mut current = id
  while current >= 0 &&
        current < folder_count &&
        depths[current] < 0 &&
        chain.length() <= folder_count {
    chain.push(current)
    current = match store.folder(current) {
      Some(folder) => folder.parent()
      None => -1
    }
  }
  let base = if current >= 0 && current < folder_count && depths[current] >= 0 {
    depths[current]
  } else {
    -1
  }
  let mut depth = base + 1
  let mut position = chain.length() - 1
  while position >= 0 {
    depths[chain[position]] = depth
    depth = depth + 1
    position = position - 1
  }
  depths[id]
}

///|
/// Build the direct-child-count index. Files are excluded: the scan engine's
/// `childcount:` never matches a file.
fn build_child_count(store : @core.Store, total : Int32) -> RangeIndex {
  let entries : Array[(Int64, Int32)] = []
  for id in 0..<store.folder_count() {
    match store.folder(id) {
      Some(folder) => entries.push((folder.child_count().to_int64(), id))
      None => ()
    }
  }
  RangeIndex::build(entries, total~)
}

///|
/// Build the optional direct-child-file-count index, folders only.
fn build_child_file_count(store : @core.Store, total : Int32) -> RangeIndex {
  let entries : Array[(Int64, Int32)] = []
  for id in 0..<store.folder_count() {
    match store.folder(id) {
      Some(folder) => entries.push((folder.num_files().to_int64(), id))
      None => ()
    }
  }
  RangeIndex::build(entries, total~)
}

///|
/// Build the optional direct-child-folder-count index, folders only.
fn build_child_folder_count(store : @core.Store, total : Int32) -> RangeIndex {
  let entries : Array[(Int64, Int32)] = []
  for id in 0..<store.folder_count() {
    match store.folder(id) {
      Some(folder) => entries.push((folder.num_folders().to_int64(), id))
      None => ()
    }
  }
  RangeIndex::build(entries, total~)
}

///|
/// Build the parent index with a counting sort instead of a comparison sort.
///
/// The value of an entry is its parent folder id, so the key space is exactly
/// the folder ids: one bucket per folder. Counting pass, prefix sums, then one
/// append per entry in id order. Entries with no parent (roots) never enter the
/// index, which matches `parent:` never matching a root.
fn build_parent(store : @core.Store, total : Int32) -> RangeIndex {
  let folder_count = store.folder_count()
  let counts : Array[Int32] = Array::makei(folder_count, fn(_) { 0 })
  let mut included = 0
  for id in 0..<folder_count {
    let parent = match store.folder(id) {
      Some(folder) => folder.parent()
      None => -1
    }
    if parent >= 0 && parent < folder_count {
      counts[parent] = counts[parent] + 1
      included = included + 1
    }
  }
  for id in 0..<store.file_count() {
    let parent = match store.file(id) {
      Some(file) => file.parent()
      None => -1
    }
    if parent >= 0 && parent < folder_count {
      counts[parent] = counts[parent] + 1
      included = included + 1
    }
  }
  let starts : Array[Int32] = Array::makei(folder_count, fn(_) { 0 })
  let mut offset = 0
  for parent in 0..<folder_count {
    starts[parent] = offset
    offset = offset + counts[parent]
  }
  let next = starts.copy()
  let ids : Array[Int32] = Array::makei(included, fn(_) { 0 })
  for id in 0..<folder_count {
    let parent = match store.folder(id) {
      Some(folder) => folder.parent()
      None => -1
    }
    if parent >= 0 && parent < folder_count {
      ids[next[parent]] = id
      next[parent] = next[parent] + 1
    }
  }
  for id in 0..<store.file_count() {
    let parent = match store.file(id) {
      Some(file) => file.parent()
      None => -1
    }
    if parent >= 0 && parent < folder_count {
      let global = folder_count + id
      ids[next[parent]] = global
      next[parent] = next[parent] + 1
    }
  }
  let values : Array[Int64] = []
  for parent in 0..<folder_count {
    let count = counts[parent]
    if count > 0 {
      for _ in 0..<count {
        values.push(parent.to_int64())
      }
    }
  }
  range_index_partitioned(values, ids, total)
}

///|
/// Restore range indexes that were already decoded.
///
/// This compatibility constructor keeps store-side lazy materialization for
/// library callers and legacy databases. New MSDB v3.3 files use
/// `restore_persisted` below, which retains encoded slices instead.
pub fn Ranges::restore(
  store : @core.Store,
  size_index~ : RangeIndex? = None,
  mtime_index~ : RangeIndex? = None,
  depth_index~ : RangeIndex? = None,
  child_count_index~ : RangeIndex? = None,
  parent_index~ : RangeIndex? = None,
  child_file_count_index~ : RangeIndex? = None,
  child_folder_count_index~ : RangeIndex? = None,
) -> Ranges {
  let mut eager = 0U
  if size_index is Some(_) {
    eager = eager | range_field_bit(Size)
  }
  if mtime_index is Some(_) {
    eager = eager | range_field_bit(MTime)
  }
  if depth_index is Some(_) {
    eager = eager | range_field_bit(Depth)
  }
  if child_count_index is Some(_) {
    eager = eager | range_field_bit(ChildCount)
  }
  if parent_index is Some(_) {
    eager = eager | range_field_bit(Parent)
  }
  if child_file_count_index is Some(_) {
    eager = eager | range_field_bit(ChildFileCount)
  }
  if child_folder_count_index is Some(_) {
    eager = eager | range_field_bit(ChildFolderCount)
  }
  {
    store,
    total: store.entry_count(),
    eager: { bits: eager, },
    size_index,
    mtime_index,
    depth_index,
    child_count_index,
    parent_index,
    child_file_count_index,
    child_folder_count_index,
    parent_paths: None,
    persisted_ranges: None,
    store_builds: 0,
    db_decodes: 0,
  }
}

///|
/// Install a v3.3 range set. `persisted_ranges` owns only fields that were not
/// decoded eagerly; every lazy access below decodes those bytes and never calls
/// a store-side builder. `decoded_fields` is diagnostic state for whitebox tests.
fn Ranges::restore_persisted(
  store : @core.Store,
  eager~ : RangeFieldSet,
  size_index~ : RangeIndex?,
  mtime_index~ : RangeIndex?,
  depth_index~ : RangeIndex?,
  child_count_index~ : RangeIndex?,
  parent_index~ : RangeIndex?,
  child_file_count_index~ : RangeIndex?,
  child_folder_count_index~ : RangeIndex?,
  parent_paths~ : ParentPaths,
  persisted_ranges~ : Array[Bytes?],
  decoded_fields~ : Int32,
) -> Ranges {
  {
    store,
    total: store.entry_count(),
    eager,
    size_index,
    mtime_index,
    depth_index,
    child_count_index,
    parent_index,
    child_file_count_index,
    child_folder_count_index,
    parent_paths: Some(parent_paths),
    persisted_ranges: Some(persisted_ranges),
    store_builds: 0,
    db_decodes: decoded_fields,
  }
}

///|
/// Encoded payload of a persisted field that has not been decoded yet.
fn Ranges::persisted_range(self : Ranges, field : RangeField) -> Bytes? {
  match self.persisted_ranges {
    Some(payloads) => payloads[range_field_position(field)]
    None => None
  }
}

///|
/// Number of bytes in one encoded RANGES field header: tag, entry count, and
/// the byte length of the varint body.
const RANGE_FIELD_HEADER_SIZE : Int32 = 9

///|
/// Zigzag-encode a signed id delta so small negative deltas stay one byte.
fn zigzag_id_delta(delta : Int32) -> UInt32 {
  (delta << 1).reinterpret_as_uint() ^ (delta >> 31).reinterpret_as_uint()
}

///|
/// Invert `zigzag_id_delta`.
fn unzigzag_id_delta(value : UInt32) -> Int32 {
  let raw = value.reinterpret_as_int()
  (raw >> 1) ^ -(raw & 1)
}

///|
/// Encode one range field.
///
/// Values are non-decreasing, so each value after the first is stored as an
/// unsigned delta. Ids rise inside each equal-value run but may drop between
/// runs, so their deltas are zigzag encoded. Both use LEB128; a dense 1M-entry
/// field shrinks from 12 MB to roughly 3–6 MB while keeping a single sequential
/// decode.
fn encode_range_payload(field : RangeField, index : RangeIndex) -> Bytes {
  let values = index.values()
  let ids = index.ids()
  let length = values.length()
  let body = @buffer.Buffer()
  if length > 0 {
    body.write_int64_le(values[0])
    body.write_uint_le(ids[0].reinterpret_as_uint())
    let mut position = 1
    while position < length {
      let delta = values[position].reinterpret_as_uint64() -
        values[position - 1].reinterpret_as_uint64()
      write_varint64(body, delta)
      write_varint(body, zigzag_id_delta(ids[position] - ids[position - 1]))
      position = position + 1
    }
  }
  let encoded = body.to_bytes()
  let buffer = @buffer.Buffer(
    capacity=RANGE_FIELD_HEADER_SIZE + encoded.length(),
  )
  buffer.write_byte(range_field_tag(field).to_byte())
  buffer.write_uint_le(length.reinterpret_as_uint())
  buffer.write_uint_le(encoded.length().reinterpret_as_uint())
  buffer.write_bytesview(encoded[:])
  buffer.to_bytes()
}

///|
/// Decode an encoded range body, optionally materializing the arrays.
///
/// Every entry is checked even when the caller only wants structural
/// validation: values must be non-decreasing, ids must rise inside an
/// equal-value run, and an id may not repeat anywhere in the field.
fn decode_range_body(
  body : BytesView,
  length : Int32,
  total : Int32,
  materialize : Bool,
  label : String,
) -> RangeIndex? raise DbError {
  let reader = DbReader::new(body)
  let values : Array[Int64] = []
  let ids : Array[Int32] = []
  if length > 0 {
    let seen : Array[Bool] = Array::makei(total, fn(_) { false })
    let mut value = reader.read_i64()
    let mut id = checked_count(reader.read_u32(), "range id")
    if id < 0 || id >= total {
      raise DbError::Corrupt(
        "\{label} range id \{id} is out of range for \{total} entries",
      )
    }
    seen[id] = true
    if materialize {
      values.push(value)
      ids.push(id)
    }
    let mut previous_value = value
    let mut previous_id = id
    let mut position = 1
    while position < length {
      let delta = reader.read_varint64()
      value = (previous_value.reinterpret_as_uint64() + delta).reinterpret_as_int64()
      let id_delta = unzigzag_id_delta(reader.read_varint())
      let next_id = previous_id.to_int64() + id_delta.to_int64()
      if next_id < 0L || next_id >= total.to_int64() {
        raise DbError::Corrupt(
          "\{label} range id is out of range for \{total} entries",
        )
      }
      id = next_id.to_int()
      if value < previous_value ||
        (value == previous_value && id <= previous_id) {
        raise DbError::Corrupt("range is not sorted by value and id")
      }
      if seen[id] {
        raise DbError::Corrupt("\{label} range contains a duplicate id \{id}")
      }
      seen[id] = true
      if materialize {
        values.push(value)
        ids.push(id)
      }
      previous_value = value
      previous_id = id
      position = position + 1
    }
  }
  reader.expect_end()
  if materialize {
    Some(RangeIndex::restore(values~, ids~, total~))
  } else {
    None
  }
}

///|
/// Decode one persisted range payload. Structural validation happens when the
/// section is loaded; this path only replays a payload that already passed it.
fn decode_range_payload(
  payload : BytesView,
  total : Int32,
) -> RangeIndex raise DbError {
  let reader = DbReader::new(payload)
  ignore(reader.read_byte())
  let length = checked_count(reader.read_u32(), "range length")
  let body_length = checked_count(reader.read_u32(), "range data length")
  let body = reader.read_bytes(body_length)
  reader.expect_end()
  match decode_range_body(body, length, total, true, "range") {
    Some(index) => index
    None => RangeIndex::empty()
  }
}

///|
/// Materialize a missing field from the correct source. `None` means the field
/// was not persisted and store-side construction is forbidden for it.
fn Ranges::missing_field(self : Ranges, field : RangeField) -> RangeIndex? {
  match self.persisted_ranges {
    Some(payloads) =>
      match payloads[range_field_position(field)] {
        Some(payload) => {
          let decoded = try decode_range_payload(payload[:], self.total) catch {
            _ => None
          } noraise {
            index => Some(index)
          }
          match decoded {
            Some(index) => {
              self.db_decodes = self.db_decodes + 1
              Some(index)
            }
            None => None
          }
        }
        None => None
      }
    None =>
      if field.is_core() {
        self.store_builds = self.store_builds + 1
        let index = match field {
          Size => build_size(self.store, self.total)
          MTime => build_mtime(self.store, self.total)
          Depth => build_depth(self.store, self.total)
          ChildCount => build_child_count(self.store, self.total)
          Parent => build_parent(self.store, self.total)
          ChildFileCount | ChildFolderCount => RangeIndex::empty()
        }
        Some(index)
      } else {
        None
      }
  }
}

///|
/// Number of entries the indexes were built over.
pub fn Ranges::entry_count(self : Ranges) -> Int32 {
  self.total
}

///|
/// The fields selected for eager construction.
pub fn Ranges::eager_fields(self : Ranges) -> RangeFieldSet {
  self.eager
}

///|
/// Whether a field is already built. A lazy field flips to `true` on first
/// access; `--stats` uses this to report only the work that actually happened.
pub fn Ranges::is_loaded(self : Ranges, field : RangeField) -> Bool {
  match field {
    Size => self.size_index is Some(_)
    MTime => self.mtime_index is Some(_)
    Depth => self.depth_index is Some(_)
    ChildCount => self.child_count_index is Some(_)
    Parent => self.parent_index is Some(_)
    ChildFileCount => self.child_file_count_index is Some(_)
    ChildFolderCount => self.child_folder_count_index is Some(_)
  }
}

///|
/// Whether a field can serve an indexed query. Core fields in a freshly built
/// or legacy index may still materialize from the store; persisted indexes only
/// report fields whose arrays or encoded slices are present.
pub fn Ranges::is_available(self : Ranges, field : RangeField) -> Bool {
  if self.is_loaded(field) {
    return true
  }
  match self.persisted_ranges {
    Some(payloads) => payloads[range_field_position(field)] is Some(_)
    None => field.is_core()
  }
}

///|
/// The size index, built on first use when it was not eager.
pub fn Ranges::size(self : Ranges) -> RangeIndex {
  match self.size_index {
    Some(index) => index
    None =>
      match self.missing_field(Size) {
        Some(index) => {
          self.size_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The modification-time index, built on first use when it was not eager.
pub fn Ranges::mtime(self : Ranges) -> RangeIndex {
  match self.mtime_index {
    Some(index) => index
    None =>
      match self.missing_field(MTime) {
        Some(index) => {
          self.mtime_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The depth index, built on first use when it was not eager.
pub fn Ranges::depth(self : Ranges) -> RangeIndex {
  match self.depth_index {
    Some(index) => index
    None =>
      match self.missing_field(Depth) {
        Some(index) => {
          self.depth_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The direct-child-count index, built on first use when it was not eager.
pub fn Ranges::child_count(self : Ranges) -> RangeIndex {
  match self.child_count_index {
    Some(index) => index
    None =>
      match self.missing_field(ChildCount) {
        Some(index) => {
          self.child_count_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The parent index, built on first use when it was not eager.
pub fn Ranges::parent(self : Ranges) -> RangeIndex {
  match self.parent_index {
    Some(index) => index
    None =>
      match self.missing_field(Parent) {
        Some(index) => {
          self.parent_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The optional direct-child-file-count index.
pub fn Ranges::child_file_count(self : Ranges) -> RangeIndex {
  match self.child_file_count_index {
    Some(index) => index
    None =>
      match self.missing_field(ChildFileCount) {
        Some(index) => {
          self.child_file_count_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The optional direct-child-folder-count index.
pub fn Ranges::child_folder_count(self : Ranges) -> RangeIndex {
  match self.child_folder_count_index {
    Some(index) => index
    None =>
      match self.missing_field(ChildFolderCount) {
        Some(index) => {
          self.child_folder_count_index = Some(index)
          index
        }
        None => RangeIndex::empty()
      }
  }
}

///|
/// The path-to-folder table. Persisted indexes install it during loading and
/// never sort paths here; only fresh or legacy indexes may derive it.
fn Ranges::parent_paths(self : Ranges) -> ParentPaths {
  match self.parent_paths {
    Some(paths) => paths
    None =>
      match self.persisted_ranges {
        Some(_) => ParentPaths::restore(paths=[], ids=[])
        None => {
          let paths = build_parent_paths(self.store)
          self.parent_paths = Some(paths)
          paths
        }
      }
  }
}

///|
/// One field by enum, building it when needed.
pub fn Ranges::field(self : Ranges, field : RangeField) -> RangeIndex {
  match field {
    Size => self.size()
    MTime => self.mtime()
    Depth => self.depth()
    ChildCount => self.child_count()
    Parent => self.parent()
    ChildFileCount => self.child_file_count()
    ChildFolderCount => self.child_folder_count()
  }
}

///|
/// Serialize one field, preferring decoded arrays and otherwise copying an
/// owned persisted slice. Fresh indexes materialize missing core fields here so
/// a database always contains the complete default set.
fn Ranges::range_payload(self : Ranges, field : RangeField) -> Bytes? {
  if self.is_loaded(field) {
    Some(encode_range_payload(field, self.field(field)))
  } else {
    match self.persisted_range(field) {
      Some(payload) => Some(payload)
      None =>
        if field.is_core() && self.persisted_ranges is None {
          Some(encode_range_payload(field, self.field(field)))
        } else {
          None
        }
    }
  }
}

///|
/// Stable on-disk tag of a range field.
fn range_field_tag(field : RangeField) -> Int32 {
  match field {
    Size => RANGE_SIZE
    MTime => RANGE_MTIME
    Depth => RANGE_DEPTH
    ChildCount => RANGE_CHILD_COUNT
    Parent => RANGE_PARENT
    ChildFileCount => RANGE_CHILD_FILE_COUNT
    ChildFolderCount => RANGE_CHILD_FOLDER_COUNT
  }
}

///|
/// Encode the path translation table without rebuilding or sorting it.
fn Ranges::parent_paths_payload(self : Ranges) -> Bytes raise DbError {
  self.parent_paths().to_bytes()
}

///|
/// Lowest folder id of an exact directory path, or `None` when the path is not
/// in the index. When nested roots duplicate a path, `parent_ids` unions every
/// copy; this lookup only reports the stable first one.
pub fn Ranges::parent_of(self : Ranges, path : BytesView) -> Int32? {
  self.parent_paths().lookup(path)
}

///|
/// Entries whose parent folder has exactly this path.
///
/// Roots have no parent and are never selected. A path that names no folder
/// yields the empty set, matching the scan predicate. When nested roots stored
/// the same path under more than one folder id, every parent bucket is unioned
/// so the query does not miss the copy that is not the lowest id.
pub fn Ranges::parent_ids(self : Ranges, path : BytesView) -> @ids.Ids {
  let paths = self.parent_paths()
  let (start, end) = paths.equal_range(path)
  if start >= end {
    return @ids.Ids::empty()
  }
  let parent = self.parent()
  let mut result = parent.equal(paths.ids[start].to_int64())
  let mut position = start + 1
  while position < end {
    result = result.union(parent.equal(paths.ids[position].to_int64()))
    position = position + 1
  }
  result
}
