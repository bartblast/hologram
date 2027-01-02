defmodule HologramFeatureTests.FilesTest do
  use HologramFeatureTests.TestCase, async: true

  alias Hologram.Assets.ChunkRegistry
  alias Hologram.MisuseError
  alias Hologram.Router.Helpers, as: RouterHelpers
  alias HologramFeatureTests.Files.Page1
  alias HologramFeatureTests.Files.Page2
  alias HologramFeatureTests.Files.StreamPage
  alias HologramFeatureTests.Files.TemplatePage
  alias HologramFeatureTests.Files.WildcardPage
  alias HologramFeatureTests.Files.WritePage
  alias Wallaby.Browser
  alias Wallaby.HTTPClient

  defp assert_result(session, expected) do
    assert_text(session, css("#result"), inspect(expected))
  end

  # Waits until a tab asked for the lock of docs/new.txt and can't have it yet.
  defp await_waiting_for_new_file(session, mode) do
    await_script(session, """
    return navigator.locks.query().then(({pending}) =>
      pending.some(({mode, name}) => mode === "#{mode}" && name === "hologram_files/DOCS/NEW.TXT")
    );
    """)
  end

  defp click_with_path(session, label, path) do
    session
    |> fill_in(css("#path"), with: path)
    |> click(button(label))
  end

  defp click_with_path_and_content(session, label, path, content) do
    session
    |> fill_in(css("#content"), with: content)
    |> click_with_path(label, path)
  end

  # Drops real files and folders on the drop zone, given by their paths on the disk. A DataTransfer
  # built by a script has no folders, so this goes through the browser's DevTools.
  defp drop(session, paths) do
    %{"x" => x, "y" => y} =
      script_result(session, """
      const rect = document.querySelector("#zone").getBoundingClientRect();
      return {x: rect.x + rect.width / 2, y: rect.y + rect.height / 2};
      """)

    data = %{items: [], files: paths, dragOperationsMask: 1}

    for type <- ["dragEnter", "dragOver", "drop"] do
      {:ok, _response} =
        HTTPClient.request(:post, session.session_url <> "/goog/cdp/execute", %{
          cmd: "Input.dispatchDragEvent",
          params: %{type: type, x: x, y: y, data: data}
        })
    end

    assert_script_result(
      session,
      "return document.querySelector('#dropped').textContent.split('\\n').filter(Boolean).length;",
      length(paths)
    )
  end

  # Holds the next write of a file in this tab open right before its end, until release_write/1 lets it go.
  # Only that one write is held.
  defp hold_next_write(session) do
    script_result(session, """
    const hold = {active: false, release: null};
    const close = FileSystemWritableFileStream.prototype.close;
    const released = new Promise((resolve) => (hold.release = resolve));

    globalThis.__writeHold = hold;

    FileSystemWritableFileStream.prototype.close = async function () {
      FileSystemWritableFileStream.prototype.close = close;
      hold.active = true;
      await released;

      return close.call(this);
    };
    """)

    session
  end

  # Whether the browser loaded the given file script, :file_system or :open_file.
  defp loads_script?(session, script) do
    # Fails for a build without the script, instead of having every page pass.
    [digest] = ChunkRegistry.lookup_type(script)

    script_result(session, """
    return performance
      .getEntriesByType("resource")
      .some((entry) => new URL(entry.name).pathname === "#{RouterHelpers.chunk_bundle_path(digest)}");
    """)
  end

  # Opens the page in a tab that has the folder docs, and starts a write there that stays open.
  defp open_tab_with_held_write(session, path, content) do
    session
    |> visit(WritePage)
    |> click_with_path("Make folders", "docs")
    |> assert_result({:make_folders, "docs", :ok})
    |> hold_next_write()
    |> click_with_path_and_content("Write file", path, content)
    |> await_script("return globalThis.__writeHold.active;")
  end

  # Puts a file of the given size in MB in the app's folder, made in the browser as it's too big for a script.
  # It's zeros with "end\n" at the end.
  defp put_big_file(session, path, size_mb) do
    script_result(session, """
    return (async () => {
      const storage = await navigator.storage.getDirectory();
      const root = await storage.getDirectoryHandle("hologram_files", {create: true});
      const file = await root.getFileHandle("#{path}", {create: true});
      const writable = await file.createWritable();
      const chunk = new Uint8Array(1024 * 1024);

      for (let i = 1; i < #{size_mb}; ++i) {
        await writable.write(chunk);
      }

      chunk.set(new TextEncoder().encode("end\\n"), chunk.length - 4);
      await writable.write(chunk);
      await writable.close();
    })();
    """)

    session
  end

  # Puts the files, given by their paths in the app's folder, in the browser's file system.
  defp put_files(session, files) do
    script_result(session, """
    return (async () => {
      const storage = await navigator.storage.getDirectory();

      for (const [path, content] of Object.entries(#{Jason.encode!(files)})) {
        const names = path.split("/");
        const fileName = names.pop();
        let directory = await storage.getDirectoryHandle("hologram_files", {create: true});

        for (const name of names) {
          directory = await directory.getDirectoryHandle(name, {create: true});
        }

        const file = await directory.getFileHandle(fileName, {create: true});
        const writable = await file.createWritable();
        await writable.write(content);
        await writable.close();
      }
    })();
    """)

    session
  end

  # Records the bytes that the page reads from files from now on: the biggest read at once, and all of them.
  # The browser's own read ahead of a stream doesn't count, only what the page takes from it.
  defp record_reads(session) do
    script_result(session, """
    const reads = {biggest: 0, total: 0};
    const arrayBuffer = Blob.prototype.arrayBuffer;
    const read = ReadableStreamDefaultReader.prototype.read;

    const record = (size) => {
      reads.biggest = Math.max(reads.biggest, size);
      reads.total += size;
    };

    globalThis.__reads = reads;

    Blob.prototype.arrayBuffer = async function () {
      const buffer = await arrayBuffer.call(this);
      record(buffer.byteLength);

      return buffer;
    };

    ReadableStreamDefaultReader.prototype.read = async function () {
      const result = await read.call(this);
      record(result.value?.byteLength ?? 0);

      return result;
    };
    """)

    session
  end

  defp release_write(session) do
    script_result(session, "globalThis.__writeHold.release();")

    session
  end

  defp write_file(folder_path, relative_path, content) do
    path = Path.join(folder_path, relative_path)

    path
    |> Path.dirname()
    |> File.mkdir_p!()

    File.write!(path, content)
  end

  describe "files in the app's folder" do
    feature "reading a file", %{session: session} do
      session
      |> visit(Page2)
      |> put_files(%{"notes.txt" => "zażółć"})
      |> click_with_path("Read file", "notes.txt")
      |> assert_result({:ok, "zażółć"})
      |> click_with_path("Read file", "missing.txt")
      |> assert_result({:error, :enoent})
      |> click_with_path("Read file", "/$hologram/files/notes.txt")
      |> assert_result({:ok, "zażółć"})
      |> click_with_path("Read file", "/notes.txt")
      |> assert_result({:error, :enoent})
    end

    feature "reading files in a callback", %{session: session} do
      session
      |> visit(Page2)
      |> put_files(%{"a.txt" => "aaa", "docs/b.txt" => "bbb"})
      |> click_with_path("Read each", "a.txt,/$hologram/files/docs/b.txt,a.txt")
      |> assert_result(["aaa", "bbb", "aaa"])
    end

    feature "rescuing the error of a missing file", %{session: session} do
      message =
        Exception.message(%File.Error{action: "read file", path: "missing.txt", reason: :enoent})

      session
      |> visit(Page2)
      |> click_with_path("Rescue error", "missing.txt")
      |> assert_result({:rescued, message})
    end

    feature "listing a folder", %{session: session} do
      session
      |> visit(Page2)
      |> click_with_path("List folder", "/")
      |> assert_result(["$hologram"])
      |> click_with_path("List folder", "/$hologram")
      |> assert_result(["drops", "files"])
      |> click_with_path("List folder", ".")
      |> assert_result([])
      |> put_files(%{"docs/a.txt" => "aaa", "docs/b.txt" => "bbb", "notes.txt" => "note"})
      |> click_with_path("List folder", "/$hologram/files")
      |> assert_result(["docs", "notes.txt"])
      |> click_with_path("List folder", "/")
      |> assert_result(["$hologram"])
      |> click_with_path("List folder", "docs")
      |> assert_result(["a.txt", "b.txt"])
      |> click_with_path("List folder", "notes.txt")
      |> assert_result({:error, :enotdir})
    end

    feature "getting the info of a file and a folder", %{session: session} do
      session =
        session
        |> visit(Page2)
        |> put_files(%{"docs/a.txt" => "hello"})

      modified_at =
        script_result(session, """
        return (async () => {
          const storage = await navigator.storage.getDirectory();
          const root = await storage.getDirectoryHandle("hologram_files");
          const docs = await root.getDirectoryHandle("docs");
          const file = await (await docs.getFileHandle("a.txt")).getFile();

          return Math.floor(file.lastModified / 1000);
        })();
        """)

      session
      |> click_with_path("Get info", "docs/a.txt")
      |> assert_result({:regular, 5, :read_write, modified_at})
      |> click_with_path("Get info", "docs")
      |> assert_result({:directory, 0, :read_write, 0})
      |> click_with_path("Get info", "/$hologram")
      |> assert_result({:directory, 0, :read, 0})
      |> click_with_path("Get info", "missing.txt")
      |> assert_result({:error, :enoent})
    end

    feature "checking what a path leads to", %{session: session} do
      session
      |> visit(Page2)
      |> put_files(%{"docs/a.txt" => "aaa"})
      |> click_with_path("Check types", "docs/a.txt")
      |> assert_result({true, true, false})
      |> click_with_path("Check types", "docs")
      |> assert_result({true, false, true})
      |> click_with_path("Check types", "missing.txt")
      |> assert_result({false, false, false})
    end

    feature "finding files by a pattern", %{session: session} do
      session
      |> visit(WildcardPage)
      |> put_files(%{"a.txt" => "aaa", "b.md" => "bbb", "docs/c.txt" => "ccc"})
      |> click_with_path("Find visible", "*.txt")
      |> assert_result(["a.txt"])
      |> click_with_path("Find visible", "**/*.{md,txt}")
      |> assert_result(["a.txt", "b.md", "docs/c.txt"])
      |> click_with_path("Find visible", "/$hologram/files/*/c.txt")
      |> assert_result(["/$hologram/files/docs/c.txt"])
      |> click_with_path("Find visible", "*.png")
      |> assert_result([])
    end

    feature "changing the working directory", %{session: session} do
      session
      |> visit(Page2)
      |> put_files(%{"docs/a.txt" => "aaa"})
      |> click_with_path("Change directory", "docs")
      |> assert_result({"/$hologram/files", "/$hologram/files/docs", {:ok, "aaa"}})
    end

    feature "reading a file after a reload", %{session: session} do
      session
      |> visit(Page2)
      |> put_files(%{"notes.txt" => "kept"})
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(Page2)
      |> click_with_path("Read file", "notes.txt")
      |> assert_result({:ok, "kept"})
    end
  end

  describe "changing files in the app's folder" do
    feature "a written file is there after a reload", %{session: session} do
      session
      |> visit(WritePage)
      |> click_with_path_and_content("Write file", "notes.txt", "zażółć")
      |> assert_result({:write_file, "notes.txt", :ok})
      |> click_with_path("Read file", "notes.txt")
      |> assert_result({:read_file, "notes.txt", {:ok, "zażółć"}})
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(WritePage)
      |> click_with_path("Read file", "/$hologram/files/notes.txt")
      |> assert_result({:read_file, "/$hologram/files/notes.txt", {:ok, "zażółć"}})
      |> click_with_path("Delete file", "notes.txt")
      |> assert_result({:delete_file, "notes.txt", :ok})
      |> click_with_path("Read file", "notes.txt")
      |> assert_result({:read_file, "notes.txt", {:error, :enoent}})
    end

    feature "tabs share the files", %{session: session} do
      session =
        session
        |> visit(WritePage)
        |> click_with_path_and_content("Write file", "notes.txt", "from the first tab")
        |> assert_result({:write_file, "notes.txt", :ok})

      first_tab = tab_handle(session)

      session
      |> open_tab(WritePage)
      |> click_with_path("Read file", "notes.txt")
      |> assert_result({:read_file, "notes.txt", {:ok, "from the first tab"}})
      |> click_with_path_and_content("Write file", "notes.txt", "from the second tab")
      |> assert_result({:write_file, "notes.txt", :ok})
      |> focus_tab(first_tab)
      |> click_with_path("Read file", "notes.txt")
      |> assert_result({:read_file, "notes.txt", {:ok, "from the second tab"}})
    end

    feature "making, listing and deleting folders", %{session: session} do
      session
      |> visit(WritePage)
      |> click_with_path("Make folders", "docs/drafts/old")
      |> assert_result({:make_folders, "docs/drafts/old", :ok})
      |> click_with_path_and_content("Write file", "docs/a.txt", "aaa")
      |> assert_result({:write_file, "docs/a.txt", :ok})
      |> click_with_path_and_content("Write file", "docs/drafts/b.txt", "bbb")
      |> assert_result({:write_file, "docs/drafts/b.txt", :ok})
      |> click_with_path("List folder", "docs")
      |> assert_result({:list_folder, "docs", {:ok, ["a.txt", "drafts"]}})
      |> click_with_path("List folder", "docs/drafts")
      |> assert_result({:list_folder, "docs/drafts", {:ok, ["b.txt", "old"]}})
      |> click_with_path("Delete folder", "docs/drafts")
      |> assert_result({:delete_folder, "docs/drafts", {:error, :eexist}})
      |> click_with_path("Delete tree", "docs")
      |> assert_result(
        {:delete_tree, "docs",
         {:ok, ["docs", "docs/a.txt", "docs/drafts", "docs/drafts/b.txt", "docs/drafts/old"]}}
      )
      |> click_with_path("List folder", ".")
      |> assert_result({:list_folder, ".", {:ok, []}})
    end

    feature "changing what is read-only", %{session: session} do
      session
      |> visit(WritePage)
      |> click_with_path_and_content("Write file", "/$hologram/drops/a.txt", "aaa")
      |> assert_result({:write_file, "/$hologram/drops/a.txt", {:error, :erofs}})
      |> click_with_path("Make folders", "/$hologram/drops/docs")
      |> assert_result({:make_folders, "/$hologram/drops/docs", {:error, :erofs}})
      |> click_with_path("Delete folder", "/$hologram/files")
      |> assert_result({:delete_folder, "/$hologram/files", {:error, :erofs}})
      |> click_with_path_and_content("Write file", "/$hologram/files", "aaa")
      |> assert_result({:write_file, "/$hologram/files", {:error, :eisdir}})
    end

    feature "two tabs that append to one file at once lose nothing", %{session: session} do
      first = visit(session, WritePage)
      first_tab = tab_handle(first)

      lines = for name <- ["first", "second"], index <- 1..20, do: "#{name} #{index}"

      second =
        first
        |> open_tab(WritePage)
        |> click_with_path("Append as second", "log.txt")

      second_tab = tab_handle(second)

      second
      |> focus_tab(first_tab)
      |> click_with_path("Append as first", "log.txt")
      |> assert_result({:append_lines, "log.txt", :ok})
      |> focus_tab(second_tab)
      |> assert_result({:append_lines, "log.txt", :ok})
      |> click_with_path("Read lines", "log.txt")
      |> assert_result({:read_lines, "log.txt", Enum.sort(lines)})
    end

    feature "a write doesn't hold up another tab's changes of other files", %{session: session} do
      first = open_tab_with_held_write(session, "docs/big.txt", "big")
      first_tab = tab_handle(first)

      first
      |> open_tab(WritePage)
      |> click_with_path("Make folders", "docs")
      |> assert_result({:make_folders, "docs", :ok})
      |> click_with_path_and_content("Write file", "docs/other.txt", "other")
      |> assert_result({:write_file, "docs/other.txt", :ok})
      |> click_with_path("Read file", "docs/other.txt")
      |> assert_result({:read_file, "docs/other.txt", {:ok, "other"}})
      |> click_with_path("Delete file", "docs/other.txt")
      |> assert_result({:delete_file, "docs/other.txt", :ok})
      |> focus_tab(first_tab)
      # The write is still held, so all of the above ran during it.
      |> assert_result({:make_folders, "docs", :ok})
      |> release_write()
      |> assert_result({:write_file, "docs/big.txt", :ok})
      |> click_with_path("Read file", "docs/big.txt")
      |> assert_result({:read_file, "docs/big.txt", {:ok, "big"}})
    end

    feature "a write waits for another tab's write of the same file", %{session: session} do
      first = open_tab_with_held_write(session, "docs/new.txt", "from the first tab")
      first_tab = tab_handle(first)

      second =
        first
        |> open_tab(WritePage)
        |> click_with_path_and_content("Write file", "docs/new.txt", "from the second tab")
        |> await_waiting_for_new_file("exclusive")
        |> assert_result(nil)

      second_tab = tab_handle(second)

      second
      |> focus_tab(first_tab)
      |> release_write()
      |> assert_result({:write_file, "docs/new.txt", :ok})
      |> focus_tab(second_tab)
      |> assert_result({:write_file, "docs/new.txt", :ok})
      |> click_with_path("Read file", "docs/new.txt")
      |> assert_result({:read_file, "docs/new.txt", {:ok, "from the second tab"}})
    end

    feature "a read of a new file waits for another tab's write of it", %{session: session} do
      first = open_tab_with_held_write(session, "docs/new.txt", "from the first tab")
      first_tab = tab_handle(first)

      second =
        first
        |> open_tab(WritePage)
        |> click_with_path("Read file", "docs/new.txt")
        |> await_waiting_for_new_file("shared")
        |> assert_result(nil)

      second_tab = tab_handle(second)

      second
      |> focus_tab(first_tab)
      |> release_write()
      |> assert_result({:write_file, "docs/new.txt", :ok})
      |> focus_tab(second_tab)
      |> assert_result({:read_file, "docs/new.txt", {:ok, "from the first tab"}})
    end
  end

  describe "dropped files" do
    @describetag :tmp_dir

    feature "reading files", %{session: session, tmp_dir: tmp_dir} do
      text_path = Path.join(tmp_dir, "notes.txt")
      image_path = Path.join(tmp_dir, "dot.png")

      File.write!(text_path, "zażółć")
      File.write!(image_path, <<137, 80, 78, 71, 0, 255>>)

      session
      |> visit(Page2)
      |> drop([text_path, image_path])
      |> click(button("Read dropped"))
      |> assert_result([
        {"notes.txt", "text/plain", {:ok, "zażółć"}},
        {"dot.png", "image/png", {:ok, <<137, 80, 78, 71, 0, 255>>}}
      ])
    end

    feature "reading a file edited after the drop", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "notes.txt")
      File.write!(path, "old")

      session =
        session
        |> visit(Page2)
        |> drop([path])
        |> click(button("Read dropped"))
        |> assert_result([{"notes.txt", "text/plain", {:ok, "old"}}])

      dropped_path = Browser.text(session, css("#dropped"))

      File.write!(path, "edited")

      # The size is the one of the edited file in Chrome. Firefox keeps the one from the drop.
      session
      |> click(button("Read dropped"))
      |> assert_result([{"notes.txt", "text/plain", {:ok, "edited"}}])
      |> click_with_path("Get size", dropped_path)
      |> assert_result({:ok, 6})
    end

    feature "a file deleted after the drop isn't there", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "notes.txt")
      File.write!(path, "note")

      session =
        session
        |> visit(Page2)
        |> drop([path])

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Check types", dropped_path)
      |> assert_result({true, true, false})

      File.rm!(path)

      session
      |> click_with_path("Check types", dropped_path)
      |> assert_result({false, false, false})
      |> click_with_path("Read file", dropped_path)
      |> assert_result({:error, :enoent})
    end

    feature "walking a folder", %{session: session, tmp_dir: tmp_dir} do
      folder_path = Path.join(tmp_dir, "album")

      write_file(folder_path, "cover.txt", "cover")
      write_file(folder_path, "nested/song.txt", "song")

      folder_path
      |> Path.join("nested/empty")
      |> File.mkdir!()

      session
      |> visit(Page2)
      |> drop([folder_path])
      |> click(button("Walk dropped"))
      |> assert_result([
        {"cover.txt", "cover"},
        {"nested", :folder},
        {"nested/empty", :folder},
        {"nested/song.txt", "song"}
      ])
    end

    feature "finding files by a pattern", %{session: session, tmp_dir: tmp_dir} do
      folder_path = Path.join(tmp_dir, "album")

      write_file(folder_path, ".hidden.txt", "hidden")
      write_file(folder_path, "cover.txt", "cover")
      write_file(folder_path, "nested/.draft.txt", "draft")
      write_file(folder_path, "nested/song.txt", "song")
      write_file(folder_path, "nested/photo.png", "photo")

      session =
        session
        |> visit(WildcardPage)
        |> drop([folder_path])

      # The page's only file calls are the ones of Path.wildcard/2, which opens no file.
      assert loads_script?(session, :file_system)
      refute loads_script?(session, :open_file)

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Find visible", dropped_path <> "/*")
      |> assert_result([dropped_path <> "/cover.txt", dropped_path <> "/nested"])
      |> click_with_path("Find all", dropped_path <> "/*")
      |> assert_result([
        dropped_path <> "/.hidden.txt",
        dropped_path <> "/cover.txt",
        dropped_path <> "/nested"
      ])
      |> click_with_path("Find visible", dropped_path <> "/**/*.txt")
      |> assert_result([dropped_path <> "/cover.txt", dropped_path <> "/nested/song.txt"])
      |> click_with_path("Find all", dropped_path <> "/**/*.txt")
      |> assert_result([
        dropped_path <> "/.hidden.txt",
        dropped_path <> "/cover.txt",
        dropped_path <> "/nested/.draft.txt",
        dropped_path <> "/nested/song.txt"
      ])
    end

    # Making a link on Windows takes a permission that most users don't have.
    @tag :skip_on_windows
    feature "links in a folder aren't there", %{session: session, tmp_dir: tmp_dir} do
      folder_path = Path.join(tmp_dir, "album")
      outside_path = Path.join(tmp_dir, "outside.txt")

      write_file(folder_path, "real/a.txt", "aaa")
      File.write!(outside_path, "outside")
      File.ln_s!(outside_path, Path.join(folder_path, "file_link"))

      folder_path
      |> Path.join("real")
      |> File.ln_s!(Path.join(folder_path, "folder_link"))

      session =
        session
        |> visit(Page2)
        |> drop([folder_path])

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("List folder", dropped_path)
      |> assert_result(["real"])
      |> click_with_path("Read file", dropped_path <> "/file_link")
      |> assert_result({:error, :enoent})
      |> click_with_path("Read file", dropped_path <> "/real/a.txt")
      |> assert_result({:ok, "aaa"})
      |> click_with_path("List folder", dropped_path <> "/folder_link")
      |> assert_result({:error, :enoent})
    end

    feature "a drop is gone after a reload", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "notes.txt")
      File.write!(path, "note")

      session =
        session
        |> visit(Page2)
        |> drop([path])

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Read file", dropped_path)
      |> assert_result({:ok, "note"})
      |> mark_document()
      |> reload()
      |> wait_for_unmarked_document()
      |> assert_page(Page2)
      |> click_with_path("Read file", dropped_path)
      |> assert_result({:error, :enoent})
      |> click_with_path("List folder", "/$hologram/drops")
      |> assert_result([])
    end
  end

  describe "streaming files" do
    @describetag :tmp_dir

    feature "by lines and by bytes", %{session: session} do
      session = visit(session, StreamPage)

      assert loads_script?(session, :file_system)
      assert loads_script?(session, :open_file)

      session
      |> put_files(%{"empty.txt" => "", "notes.txt" => "zażółć\r\n\nlast"})
      |> click_with_path("Stream lines", "notes.txt")
      |> assert_result({:stream_lines, ["zażółć\n", "\n", "last"]})
      |> click_with_path("Stream bytes", "notes.txt")
      |> assert_result(
        {:stream_bytes, ["zaż", <<0xC3, 0xB3, 0xC5, 0x82>>, "ć\r\n", "\nlas", "t"]}
      )
      |> click_with_path("Count parts", "notes.txt")
      |> assert_result({:count_parts, {3, 5}})
      |> click_with_path("Stream lines", "empty.txt")
      |> assert_result({:stream_lines, []})
    end

    feature "with a byte order mark and an offset", %{session: session} do
      session
      |> visit(StreamPage)
      |> put_files(%{"notes.txt" => "\uFEFFabcd\nef"})
      |> click_with_path("Stream with modes", "notes.txt")
      |> assert_result({:stream_with_modes, {["abcd\n", "ef"], ["cd\n", "ef"], ["abcd\n", "ef"]}})
    end

    feature "a missing file", %{session: session} do
      message =
        Exception.message(%File.Error{action: "stream", path: "missing.txt", reason: :enoent})

      session
      |> visit(StreamPage)
      |> click_with_path("Rescue error", "missing.txt")
      |> assert_result({:rescue_error, {:rescued, message}})
    end

    feature "a big file without having it in memory", %{session: session} do
      size = 50 * 1024 * 1024

      session =
        session
        |> visit(StreamPage)
        |> put_big_file("big.bin", 50)
        |> record_reads()
        |> click_with_path("Measure", "big.bin")
        |> assert_result({:measure, {800, size, "end\n"}})

      assert %{"biggest" => biggest, "total" => ^size} =
               script_result(session, "return globalThis.__reads;")

      # OTP asks for the part and what it reads ahead, 64 KB each.
      assert biggest <= 131_072
    end

    feature "a dropped file", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "notes.txt")
      File.write!(path, "\uFEFFabcd\nef")

      session =
        session
        |> visit(StreamPage)
        |> drop([path])

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Stream lines", dropped_path)
      |> assert_result({:stream_lines, ["\uFEFFabcd\n", "ef"]})
      |> click_with_path("Stream bytes", dropped_path)
      |> assert_result({:stream_bytes, ["\uFEFFa", "bcd\n", "ef"]})
      |> click_with_path("Count parts", dropped_path)
      |> assert_result({:count_parts, {2, 3}})
      |> click_with_path("Stream with modes", dropped_path)
      |> assert_result({:stream_with_modes, {["abcd\n", "ef"], ["cd\n", "ef"], ["abcd\n", "ef"]}})
    end

    feature "a dropped file that changes after the drop", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "log.txt")
      File.write!(path, "first\n")

      session =
        session
        |> visit(StreamPage)
        |> drop([path])

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Stream lines", dropped_path)
      |> assert_result({:stream_lines, ["first\n"]})

      File.write!(path, "second\n", [:append])

      session
      |> click_with_path("Stream lines", dropped_path)
      |> assert_result({:stream_lines, ["first\n", "second\n"]})

      File.rm!(path)

      message =
        Exception.message(%File.Error{action: "stream", path: dropped_path, reason: :enoent})

      session
      |> click_with_path("Rescue error", dropped_path)
      |> assert_result({:rescue_error, {:rescued, message}})
    end

    feature "only the first lines of a big dropped file", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "log.txt")
      File.write!(path, ["first\n", "second\n", String.duplicate("more\n", 4_000_000)])

      session =
        session
        |> visit(StreamPage)
        |> drop([path])
        |> record_reads()

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Take lines", dropped_path)
      |> assert_result({:take_lines, ["first", "second"]})

      # The file has 20 MB. How big the chunks of its stream are is up to the browser.
      assert script_result(session, "return globalThis.__reads.total;") < 5_000_000
    end

    feature "a big dropped file to its end", %{session: session, tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "big.bin")
      size = 50 * 1024 * 1024
      File.write!(path, [:binary.copy(<<0>>, size - 4), "end\n"])

      session =
        session
        |> visit(StreamPage)
        |> drop([path])

      dropped_path = Browser.text(session, css("#dropped"))

      session
      |> click_with_path("Measure", dropped_path)
      |> assert_result({:measure, {800, size, "end\n"}})
    end

    feature "in DB.transaction/2", %{session: session} do
      message =
        "can't wait for :prim_file.open_nif/2 in a callback passed to Hologram.DB.transaction/2, because code there can't wait. Do it in an action instead, outside any callback passed to JavaScript or to a function that can't wait, like DB.transaction/2."

      assert_client_error(session, MisuseError, message, fn ->
        session
        |> visit(StreamPage)
        |> put_files(%{"notes.txt" => "note"})
        |> click_with_path("Stream in transaction", "notes.txt")
      end)
    end
  end

  feature "opening a file", %{session: session} do
    message = "Function :file.open/2 is not yet ported for files"

    session =
      session
      |> visit(StreamPage)
      |> put_files(%{"notes.txt" => "note"})

    assert_js_error(session, message, fn ->
      click_with_path(session, "Open file", "notes.txt")
    end)
  end

  feature "reading a file in a template", %{session: session} do
    message =
      "can't wait for :file.read_file/2 in the template of #{inspect(TemplatePage)}, because code there can't wait. Do it in an action instead, outside any callback passed to JavaScript or to a function that can't wait, like DB.transaction/2."

    assert_client_error(session, MisuseError, message, fn ->
      session
      |> visit(TemplatePage)
      |> click(button("Read in template"))
    end)
  end

  feature "reading a file after a client-side navigation from a page that reads none", %{
    session: session
  } do
    session =
      session
      |> visit(Page1)
      |> mark_document()
      |> put_files(%{"notes.txt" => "note"})

    refute loads_script?(session, :file_system)

    session
    |> click(link("Page 2 link"))
    |> assert_page(Page2)
    |> assert_script_result("return globalThis.__hologramMarkedDocument;", true)
    |> click_with_path("Read file", "notes.txt")
    |> assert_result({:ok, "note"})

    assert loads_script?(session, :file_system)
    refute loads_script?(session, :open_file)
  end
end
