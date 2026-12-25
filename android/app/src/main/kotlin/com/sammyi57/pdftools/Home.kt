package com.sammyi57.pdftools

import androidx.compose.foundation.background
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.runtime.Composable
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// Tokenized search: every word in the query must appear somewhere in the target. "split text" finds "Split PDF by Text".
private fun matches(target: String, tokens: List<String>) = target.lowercase().let { t -> tokens.all { it in t } }

@Composable
fun Home() {
  val nav = LocalNav.current
  val scope = rememberCoroutineScope()
  var openFailure by remember { mutableStateOf<String?>(null) }
  val directPdfPicker = rememberLauncherForActivityResult(
    ActivityResultContracts.GetContent()) { uri ->
    if(uri!=null) scope.launch {
      try {
        val imported=importIncoming(uri)
          ?: error("The selected PDF could not be imported")
        nav.viewer(imported.path, imported.name)
      }catch(e:Exception){
        openFailure=e.message ?: "Cannot open PDF"
      }
    }
  }
  var q by rememberSaveable { mutableStateOf("") }
  var sendTarget by remember { mutableStateOf<Pair<Saved, Boolean>?>(null) }
  var targetPages by remember { mutableStateOf(0) }
  var recentConfirm by remember { mutableStateOf<Triple<String, String, () -> Unit>?>(null) }
  var recentSelecting by remember { mutableStateOf(false) }
  var recentSelected by remember { mutableStateOf(setOf<String>()) }
  androidx.compose.runtime.LaunchedEffect(sendTarget) {
    val f = sendTarget?.first ?: return@LaunchedEffect
    targetPages = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
      runCatching { com.tom_roush.pdfbox.pdmodel.PDDocument.load(java.io.File(f.path))
        .use { it.numberOfPages } }.getOrDefault(0)
    }
  }
  val files = remember(Store.version) { listAllFiles() }
  val tokens = q.trim().lowercase().split(Regex("\\s+")).filter { it.isNotEmpty() }
  val searching = tokens.isNotEmpty()
  val tools = if (searching) TOOLS.filter { matches("${it.title} ${it.desc}", tokens) } else TOOLS
  val found = if (searching) files.filter { matches(it.name, tokens) } else emptyList()
  // Camera lives inside Combine & split and launches the existing scanner.
  val sections = remember { SECTIONS.indices.filter { si -> TOOLS.any { it.section == si } } }
  var section by rememberSaveable { mutableStateOf(-1) } // -1: every section

  Screen {
    LargeTitle("Tools", "${TOOLS.size} tools. Everything runs on this phone.")
    // Always accessible: no need to start a new scan or choose an editing
    // workflow merely to open an existing PDF for viewing and editing.
    Btn("Open PDF from device",Modifier.fillMaxWidth(),
      I.fileDocumentEditOutline,kind=BtnKind.Secondary,
      onClick={ directPdfPicker.launch("application/pdf") })
    openFailure?.let { error ->
      T(error,Type.small,c.sub)
    }
    SearchField(q, { q = it }, "Merge, split, compress…")

    if (!searching) {
      val recentScans = remember(Store.version) { listDocs() }
      if (recentScans.isNotEmpty()) {
        GroupLabel("Resume scans · ${recentScans.size}", "Clear all", onAction = {
          recentConfirm = Triple(
            "Clear all scans?",
            "All ${recentScans.size} saved scan drafts will be removed.",
          ) {
            recentScans.forEach { deleteDoc(it.id) }
            Store.refreshOnly()
          }
        })
        Group {
          recentScans.take(12).forEachIndexed { i, d ->
            ListRow(d.name, first = i == 0, lead = { Icon(I.fileDocumentEditOutline) },
              subtitle = "${plural(d.pages.size, "page")} · ${if (d.isDirty()) "Auto-saved draft" else "Saved PDF"}",
              onClick = { nav.scan(d.id) }) {
              IconBtn(I.deleteOutline, 18.dp, c.sub, "Delete scan") {
                recentConfirm = Triple(
                  "Delete this scan?",
                  "\"${d.name}\" will be removed from Resume scans.",
                ) {
                  deleteDoc(d.id)
                  Store.refreshOnly()
                }
              }
            }
          }
        }
      }
      val editSessions = Drafts.history
      if (editSessions.isNotEmpty()) {
        GroupLabel("Continue PDF editing · ${editSessions.size}", "Clear all", onAction = {
          recentConfirm = Triple(
            "Clear all editing drafts?",
            "All ${editSessions.size} PDF editing drafts will be removed.",
          ) {
            editSessions.toList().forEach { Drafts.discard(it) }
          }
        })
        Group {
          editSessions.take(15).forEachIndexed { i, draft ->
            ListRow(
              draft.files.firstOrNull()?.name ?: "PDF draft",
              first = i == 0,
              lead = { Icon(I.fileDocumentEditOutline) },
              subtitle = "${toolById(draft.tool)?.title ?: draft.tool} · Autosaved",
              onClick = {
                Drafts.resume(draft)
                nav.tool(draft.tool, resume = true)
              },
            ) {
              IconBtn(I.deleteOutline, 18.dp, c.sub, "Delete draft") {
                Drafts.discard(draft)
              }
            }
          }
        }
      }
      if (files.isNotEmpty()) Stagger(1) {
        val visibleRecent = files.take(12)
        val activeSelected = recentSelected.intersect(visibleRecent.map { it.path }.toSet())
        RecentPanel(
          visibleRecent,
          selecting = recentSelecting,
          selected = activeSelected,
          onAll = { nav.show(Tab.Files) },
          onToggleSelectMode = {
            recentSelecting = !recentSelecting
            if (!recentSelecting) recentSelected = emptySet()
          },
          onToggleItem = { path ->
            recentSelected = if (path in recentSelected) recentSelected - path else recentSelected + path
          },
          onSelectAll = {
            val allVisible = visibleRecent.map { it.path }.toSet()
            recentSelected = if (activeSelected.size == allVisible.size) emptySet() else allVisible
          },
          onOpen = { file -> scanProjectForPdf(file.path)?.let { nav.scan(it.id) } ?: openFile(file.path, file.name) },
          onShare = { file ->
            if (file.name.endsWith(".pdf", ignoreCase = true)) sendTarget = file to false
            else share(file.path, file.name)
          },
          onCart = { file -> sendTarget = file to true },
          onDeleteOne = { file ->
            recentConfirm = Triple(
              "Delete this file?",
              "\"${file.name}\" will be removed from this phone.",
            ) { removeFile(file.path) }
          },
          onDeleteSelected = {
            val targets = activeSelected.toList()
            if (targets.isNotEmpty()) {
              recentConfirm = Triple(
                "Delete ${targets.size} files?",
                "Selected recent files will be removed from this phone.",
              ) {
                removeFiles(targets)
                recentSelected = emptySet()
                recentSelecting = false
              }
            }
          },
          onDeleteAll = {
            val targets = files.map { it.path }
            recentConfirm = Triple(
              "Delete all recent files?",
              "All ${targets.size} recent files will be removed from this phone.",
            ) {
              removeFiles(targets)
              recentSelected = emptySet()
              recentSelecting = false
            }
          },
        )
      }
      Row(
        Modifier.padding(top = 22.dp).horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
      ) {
        Chip("All tools", section == -1) { section = -1 }
        sections.forEach { si -> Chip(SECTIONS[si], section == si) { section = si } }
      }
    }

    if (found.isNotEmpty()) {
      GroupLabel("Files", "All files", { nav.show(Tab.Files) })
      Group {
        found.take(5).forEachIndexed { i, f ->
          ListRow(
            stem(f.name), first = i == 0, lead = { DocGlyph(kindOf(f.name)) }, marquee = true,
            subtitle = "${fmtSize(f.size)} · ${fmtDate(f.modified)}", onClick = { scanProjectForPdf(f.path)?.let { nav.scan(it.id) } ?: openFile(f.path, f.name) },
          ) {
              IconBtn(I.plusBoxMultipleOutline, 18.dp, c.accent, "Add to Cart") {
                sendTarget = f to true
              }
              IconBtn(I.shareVariantOutline, 18.dp, c.sub, "Share") {
                if (f.name.endsWith(".pdf", ignoreCase = true)) sendTarget = f to false
                else share(f.path, f.name)
              }
            }
        }
      }
    }

    // Pinned tools first, in the order they were pinned (hold any tool, or use the pin on its screen).
    val pinned = Pins.ids.mapNotNull { toolById(it) }
    if (!searching && section == -1 && pinned.isNotEmpty()) {
      Stagger(2) {
        Column {
          GroupLabel("Pinned · ${pinned.size}")
          ToolGrid(pinned, shared = false) { nav.tool(it.id) } // the section below owns the flying art
        }
      }
    }

    SECTIONS.forEachIndexed { si, name ->
      if (!searching && section != -1 && section != si) return@forEachIndexed
      val items = tools.filter { it.section == si }
      if (items.isEmpty()) return@forEachIndexed
      Stagger(si + 3) {
        Column {
          GroupLabel("$name · ${items.size}")
          ToolGrid(items) { nav.tool(it.id) }
        }
      }
    }

    if (tools.isEmpty() && found.isEmpty()) {
      T("No tools or files match \"${q.trim()}\". Try \"merge\", \"split\" or \"compress\".", Type.body, c.sub, Modifier.fillMaxWidth().padding(top = 40.dp, start = 24.dp, end = 24.dp), align = TextAlign.Center)
    }
  }
  sendTarget?.let { target ->
    if (targetPages > 0) PdfSendPicker(
      target.first.path, target.first.name, 1, targetPages,
      target.second, onClose = { sendTarget = null })
  }
  recentConfirm?.let { (title, message, run) ->
    ConfirmDialog(
      title = title,
      message = message,
      confirmLabel = "Delete",
      danger = true,
      onDismiss = { recentConfirm = null },
      onConfirm = run,
    )
  }
}

private fun greeting(): String = when (Calendar.getInstance().get(Calendar.HOUR_OF_DAY)) {
  in 5..11 -> "Good morning!"
  in 12..16 -> "Good afternoon!"
  else -> "Good evening!"
}

// The loud card: a warm gradient and one plain sentence about what's on the phone, with little icons in the words.
@Composable
private fun Hero(files: List<Saved>, onScan: () -> Unit) {
  val shape = RoundedCornerShape(Radius.hero)
  val today = files.count { dayLabel(it.modified).startsWith("Today") }
  val bytes = files.sumOf { it.size }
  val soft = Brand.cool
  // Short on purpose: the numbers sit in the stats row below, so the sentence only says hello and points at the camera.
  val sentence = buildAnnotatedString {
    withStyle(SpanStyle(color = Color.White)) { append(greeting()) }
    withStyle(SpanStyle(color = soft)) { append(" Ready to ") }
    appendInlineContent("cam", "[camera]")
    withStyle(SpanStyle(color = Color.White)) { append(" scan?") }
  }
  // Sized in sp like the words, so it follows the font scale. The glyph's body spans 2..20 of its 24 box: dropping it by
  // 4/24 sits the camera on the baseline, about as tall as a capital.
  val camSize = Type.hero.fontSize
  val drop = with(androidx.compose.ui.platform.LocalDensity.current) { (camSize * (4f / 24f)).toDp() }
  val inline = mapOf(
    "cam" to InlineTextContent(Placeholder(1.1.em, 1.em, PlaceholderVerticalAlign.AboveBaseline)) {
      Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) {
        BasicText(
          String(Character.toChars(I.cameraOutline)), Modifier.offset(y = drop),
          TextStyle(fontFamily = Poppins, fontSize = camSize, lineHeight = camSize, color = Color.White),
        )
      }
    },
  )
  Column(
    Modifier.padding(top = 16.dp).fillMaxWidth().tap(shape = shape, scaleTo = 0.98f, label = "Scan a document", onClick = onScan)
      .clip(shape).glow(c.hero, 0.9f, 1.05f).padding(22.dp), // Black Cherry with Tangerine rising from the bottom right
  ) {
    Row(verticalAlignment = Alignment.CenterVertically) {
      T(SimpleDateFormat("EEE, d MMM", Locale.getDefault()).format(Date()), Type.bold.copy(fontSize = Type.bold.fontSize * 1.1f), Color.White.copy(alpha = 0.85f), Modifier.weight(1f))
      if (Backup.state.enabled) {
        Row(Modifier.background(Color.White.copy(alpha = 0.16f), CircleShape).padding(horizontal = 10.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
          Icon(I.googleDrive, 14.dp, Color.White)
          Spacer(Modifier.size(5.dp))
          T(if (Backup.syncing) "Syncing" else "Synced", Type.num, Color.White)
        }
      }
    }
    BasicText(sentence, Modifier.padding(top = 14.dp), Type.hero, inlineContent = inline)
    Spacer(Modifier.height(26.dp))
    Row(verticalAlignment = Alignment.Bottom) {
      Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Stat("Today", plural(today, "file"))
        Stat("On phone", fmtSize(bytes).ifEmpty { "0 KB" })
      }
      Row(
        Modifier.background(Brand.cool, CircleShape).padding(start = 14.dp, end = 10.dp, top = 9.dp, bottom = 9.dp),
        verticalAlignment = Alignment.CenterVertically,
      ) {
        T("Open camera", Type.label, Brand.cherry)
        Spacer(Modifier.size(4.dp))
        Icon(I.arrowRight, 16.dp, Brand.cherry)
      }
    }
  }
}

// Two cards a row, each the height of the taller one, so titles and descriptions line up across the grid.
@Composable
private fun ToolGrid(items: List<Tool>, shared: Boolean = true, onOpen: (Tool) -> Unit) {
  Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
    items.chunked(2).forEach { pair ->
      Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        pair.forEach { t -> ToolCard(t, Modifier.weight(1f), shared) { onOpen(t) } }
        if (pair.size == 1) Spacer(Modifier.weight(1f))
      }
    }
  }
}

@Composable
private fun ToolCard(t: Tool, modifier: Modifier, shared: Boolean, onClick: () -> Unit) {
  val shape = RoundedCornerShape(Radius.group)
  val pinned = t.id in Pins.ids
  Box(
    modifier.fillMaxHeight().tap(shape = shape, scaleTo = 0.96f, label = t.title, onClick = onClick)
      .background(c.surface, shape).border(0.6.dp, c.lineStrong, shape),
  ) {
    Column(Modifier.padding(14.dp)) {
      ArtTile(t.id, 46.dp, if (shared) Modifier.sharedArt(t.id) else Modifier)
      T(t.title, Type.bold, modifier = Modifier.padding(top = 12.dp), maxLines = 2)
      T(t.desc, Type.small.copy(fontSize = 12.sp, lineHeight = 17.sp), c.sub, Modifier.padding(top = 4.dp), maxLines = 2)
    }
    // Always there, so pinning is found without a hidden long-press: faint outline off, solid Tangerine on.
    Box(Modifier.align(Alignment.TopEnd).padding(4.dp)) {
      IconBtn(if (pinned) I.pin else I.pinOutline, 18.dp, if (pinned) c.accent else c.faint, if (pinned) "Unpin ${t.title}" else "Pin ${t.title} to the top") { Pins.toggle(t.id) }
    }
  }
}

@Composable
private fun Stat(label: String, value: String) {
  Column {
    T(label, Type.num.copy(fontSize = Type.num.fontSize * 0.95f), Color.White.copy(alpha = 0.7f))
    T(value, Type.bold, Color.White)
  }
}

// The quiet card under the loud one: Cool Blue with Black Cherry type, kept compact: small label, one line per file,
// a small round share button.
@Composable
private fun RecentPanel(
  recent: List<Saved>,
  selecting: Boolean,
  selected: Set<String>,
  onAll: () -> Unit,
  onToggleSelectMode: () -> Unit,
  onToggleItem: (String) -> Unit,
  onSelectAll: () -> Unit,
  onOpen: (Saved) -> Unit,
  onShare: (Saved) -> Unit,
  onCart: (Saved) -> Unit,
  onDeleteOne: (Saved) -> Unit,
  onDeleteSelected: () -> Unit,
  onDeleteAll: () -> Unit,
) {
  val shape = RoundedCornerShape(Radius.card)
  val ink = Brand.cherry
  val dim = ink.copy(alpha = 0.62f)
  Column(Modifier.padding(top = 12.dp).fillMaxWidth().clip(shape).background(Brand.cool, shape).grain().padding(start = 16.dp, end = 10.dp, top = 12.dp, bottom = 6.dp)) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
      T(if (selecting) "${selected.size} SELECTED" else "RECENT", Type.caption, dim, Modifier.weight(1f))
      if (selecting) {
        T(
          if (selected.size == recent.size) "None" else "All",
          Type.small,
          ink,
          Modifier.tap(scaleTo = 0.92f, onClick = onSelectAll).padding(horizontal = 6.dp, vertical = 2.dp),
        )
        if (selected.isNotEmpty()) {
          T(
            "Delete (${selected.size})",
            Type.small,
            ink,
            Modifier.tap(scaleTo = 0.92f, onClick = onDeleteSelected).padding(horizontal = 6.dp, vertical = 2.dp),
          )
        }
        T("Cancel", Type.small, dim, Modifier.tap(scaleTo = 0.92f, onClick = onToggleSelectMode).padding(horizontal = 6.dp, vertical = 2.dp))
      } else {
        T("Select", Type.small, dim, Modifier.tap(scaleTo = 0.92f, onClick = onToggleSelectMode).padding(horizontal = 6.dp, vertical = 2.dp))
        T("Clear all", Type.small, ink, Modifier.tap(scaleTo = 0.92f, onClick = onDeleteAll).padding(horizontal = 6.dp, vertical = 2.dp))
        T("All files", Type.small, dim, Modifier.tap(scaleTo = 0.92f, onClick = onAll).padding(horizontal = 6.dp, vertical = 2.dp))
      }
    }
    recent.forEach { f ->
      val isSelected = f.path in selected
      Row(
        Modifier
          .fillMaxWidth()
          .tap(
            scaleTo = 0.98f,
            label = if (selecting) "Select ${stem(f.name)}" else "Open ${stem(f.name)}",
            onLongClick = {
              if (!selecting) onToggleSelectMode()
              onToggleItem(f.path)
            },
          ) {
            if (selecting) onToggleItem(f.path) else onOpen(f)
          }
          .padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
      ) {
        if (selecting) {
          Icon(if (isSelected) I.checkboxMarked else I.checkboxBlankOutline, 20.dp, ink)
          Spacer(Modifier.size(10.dp))
        }
        Column(Modifier.weight(1f)) {
          Marquee(stem(f.name), Type.item, ink)
          T("${kindOf(f.name).name.uppercase()} · ${fmtSize(f.size)} · ${fmtDate(f.modified)}", Type.small.copy(fontSize = 11.5.sp, lineHeight = 15.sp), dim, maxLines = 1)
        }
        if (!selecting) {
          Spacer(Modifier.size(8.dp))
          if (f.name.endsWith(".pdf", ignoreCase = true)) {
            RoundBtn(I.plusBoxMultipleOutline, ink, Brand.cool, 34.dp, "Add to Cart") { onCart(f) }
          }
          RoundBtn(I.shareVariantOutline, ink, Brand.cool, 34.dp, "Share") { onShare(f) }
          RoundBtn(I.deleteOutline, ink, Brand.cool, 34.dp, "Delete") { onDeleteOne(f) }
        }
      }
    }
  }
}
