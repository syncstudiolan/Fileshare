package com.sammyi57.pdftools

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.min

/** All positions and sizes are normalized relative to the printable page.
 * Keep the original shots untouched. Rendering and PDF export use the exact
 * same layoutScanPage() placements in doc.json.
 */
fun defaultEditorPlacements(page: ScanPage, pageW: Float = 595.28f,
  pageH: Float = 841.89f): List<ScanPlacement> {
  if (page.kind == "id" || page.shots.size > 1) {
    return defaultIdPlacements(page.shots.size, pageW, pageH)
  }
  val shot = page.shots.firstOrNull() ?: return emptyList()
  val aw = shot.shownW.coerceAtLeast(1).toFloat()
  val ah = shot.shownH.coerceAtLeast(1).toFloat()
  val margin = 36f
  val k = min((pageW - 2f * margin) / aw, (pageH - 2f * margin) / ah)
  val w = (aw * k / pageW).coerceIn(0.08f, 1f)
  val h = (ah * k / pageH).coerceIn(0.045f, 1f)
  return listOf(ScanPlacement(
    x = ((1f - w) / 2f).coerceIn(0f, 1f - w),
    y = ((1f - h) / 2f).coerceIn(0f, 1f - h),
    w = w,
    h = h,
    sourceIndex = 0,
  ))
}

fun editCardPlacement(page: ScanPage, source: Int,
  dx: Float = 0f, dy: Float = 0f, resize: Boolean = false): ScanPage {
  val pageW = if (page.size.startsWith("Legal")) 612f else 595.28f
  val pageH = if (page.size.startsWith("Legal")) 1008f else 841.89f
  val slots = page.placements.ifEmpty { defaultEditorPlacements(page, pageW, pageH) }
  return page.copy(placements=slots.map { slot ->
    if(slot.sourceIndex!=source)slot else {
      if(resize){
        slot.copy(w=(slot.w+dx).coerceIn(.08f,1f-slot.x),
          h=(slot.h+dy).coerceIn(.045f,1f-slot.y))
      }else{
        slot.copy(x=(slot.x+dx).coerceIn(0f,1f-slot.w),
          y=(slot.y+dy).coerceIn(0f,1f-slot.h))
      }
    }
  })
}

fun reorderCardPlacement(page: ScanPage, source: Int, toFront: Boolean): ScanPage {
  val pageW = if (page.size.startsWith("Legal")) 612f else 595.28f
  val pageH = if (page.size.startsWith("Legal")) 1008f else 841.89f
  val slots = page.placements.ifEmpty { defaultEditorPlacements(page, pageW, pageH) }
  val element=slots.firstOrNull { it.sourceIndex==source } ?: return page
  val other=slots.filterNot { it.sourceIndex==source }
  return page.copy(placements=if(toFront)other+element else listOf(element)+other)
}

fun deleteCardPlacement(page: ScanPage, source: Int): ScanPage {
  if (page.shots.size <= 1 || source !in page.shots.indices) return page
  val pageW = if (page.size.startsWith("Legal")) 612f else 595.28f
  val pageH = if (page.size.startsWith("Legal")) 1008f else 841.89f
  val slots = page.placements.ifEmpty { defaultEditorPlacements(page, pageW, pageH) }
  val remainingShots = page.shots.filterIndexed { i, _ -> i != source }
  val remainingSlots = slots.mapNotNull { slot ->
    when {
      slot.sourceIndex == source -> null
      slot.sourceIndex > source -> slot.copy(sourceIndex = slot.sourceIndex - 1)
      else -> slot
    }
  }
  return page.copy(shots = remainingShots, placements = remainingSlots)
}

@Composable
fun IdCardLayoutEditor(
  page: ScanPage,
  onChange: (ScanPage) -> Unit,
  onCrop: (Int) -> Unit,
  onClose: () -> Unit,
) {
  val currentPage by rememberUpdatedState(page)
  val latestChange by rememberUpdatedState(onChange)
  val density=LocalDensity.current
  var selected by remember(page.id) { mutableIntStateOf(0) }
  val legal=page.size.startsWith("Legal")
  val pageW=if(legal)612f else 595.28f
  val pageH=if(legal)1008f else 841.89f
  val placements=page.placements.ifEmpty {
    defaultEditorPlacements(page,pageW,pageH)
  }
  FullSheet(onClose,ScanUi.bg){
    Column(Modifier.fillMaxSize().statusBarsPadding()
      .navigationBarsPadding().padding(12.dp),
      verticalArrangement=Arrangement.spacedBy(10.dp)) {
      Row(Modifier.fillMaxWidth(),verticalAlignment=Alignment.CenterVertically) {
        Tap(I.arrowLeft,"Back to PDF editor",onClick=onClose)
        T(if (page.kind == "id") "ID Card Layout" else "Page Layout & Resize",
          Type.bold.copy(fontSize=17.sp),
          ScanUi.text,Modifier.weight(1f))
        T("Done",Type.bold,ScanUi.accent,
          Modifier.tap { onClose() }.padding(12.dp))
      }
      Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
        horizontalArrangement=Arrangement.spacedBy(12.dp)) {
        listOf("A4-portrait" to "A4","Legal-portrait" to "Legal").forEach { (format,label) ->
          val active=page.size==format
          T(label,Type.bold,
            if(active)ScanUi.accent else ScanUi.dim,
            Modifier.tap { onChange(page.copy(size=format,
              placements=placements)) }.padding(10.dp))
        }
        T("Auto arrange",Type.bold,ScanUi.accent,
          Modifier.tap {
            val w=if(currentPage.size.startsWith("Legal"))612f else 595.28f
            val h=if(currentPage.size.startsWith("Legal"))1008f else 841.89f
            latestChange(currentPage.copy(placements=
              defaultEditorPlacements(currentPage,w,h)))
          }.padding(10.dp))
      }
      T("Drag a card to move. Drag its lower-right corner to resize. "
        +"Select any card to crop or change its layer.",
        Type.small,ScanUi.dim)
      BoxWithConstraints(Modifier.fillMaxWidth().weight(1f),
        contentAlignment=Alignment.Center) {
        val ratio=pageW/pageH
        val width=min((maxWidth-12.dp).value,
          (maxHeight-12.dp).value*ratio).coerceAtLeast(50f).dp
        val height=width/ratio
        val widthPx=with(density){width.toPx()}
        val heightPx=with(density){height.toPx()}
        Box(Modifier.size(width,height).background(Color.White)
          .border(1.dp,ScanUi.line)) {
          placements.forEach { slot ->
            if(slot.sourceIndex in page.shots.indices){
              val index=slot.sourceIndex
              val shot=page.shots[index]
              val bitmap=rememberBitmap(shot.out ?: shot.src,800)
              Box(Modifier
                .offset((slot.x*width.value).dp,(slot.y*height.value).dp)
                .size((slot.w*width.value).dp,(slot.h*height.value).dp)
                .background(Color(0xFFE7F1F5))
                .border(if(selected==index)2.dp else 1.dp,
                  if(selected==index)ScanUi.accent else ScanUi.dim)
                .pointerInput(index,widthPx,heightPx) {
                  detectDragGestures(onDragStart={selected=index}) { change,drag ->
                    change.consume()
                    latestChange(editCardPlacement(currentPage,index,
                      drag.x/widthPx,drag.y/heightPx))
                  }
                }
                .tap { selected=index }) {
                if(bitmap!=null)Image(bitmap,null,Modifier.fillMaxSize(),
                  contentScale=ContentScale.FillBounds)
                if(page.shots.size > 1){
                  Box(Modifier.align(Alignment.TopEnd).padding(4.dp).size(24.dp)
                    .background(Color(0xFFD32F2F),RoundedCornerShape(12.dp))
                    .tap(label="Delete card") {
                      val next = deleteCardPlacement(currentPage, index)
                      selected = selected.coerceIn(0, (next.shots.size - 1).coerceAtLeast(0))
                      latestChange(next)
                    },contentAlignment=Alignment.Center) {
                    Icon(I.close,15.dp,Color.White)
                  }
                }
                if(selected==index){
                  Box(Modifier.align(Alignment.BottomEnd).size(27.dp)
                    .background(ScanUi.accent,RoundedCornerShape(4.dp))
                    .pointerInput(index,widthPx,heightPx) {
                      detectDragGestures { change,drag ->
                        change.consume()
                        latestChange(editCardPlacement(currentPage,index,
                          drag.x/widthPx,drag.y/heightPx,resize=true))
                      }
                    },contentAlignment=Alignment.Center) {
                    Icon(I.resize,18.dp,ScanUi.onAccent)
                  }
                }
              }
            }
          }
        }
      }
      Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
        horizontalArrangement=Arrangement.spacedBy(8.dp)) {
        Btn("Crop selected",Modifier.width(132.dp),I.crop,BtnKind.Secondary,
          height=45.dp,onClick={ onCrop(selected) })
        if(page.shots.size > 1){
          Btn("Delete side",Modifier.width(128.dp),I.close,BtnKind.Secondary,
            height=45.dp) {
            val next = deleteCardPlacement(currentPage, selected)
            selected = selected.coerceIn(0, (next.shots.size - 1).coerceAtLeast(0))
            latestChange(next)
          }
        }
        Btn("Bring front",Modifier.width(128.dp),I.plus,BtnKind.Secondary,
          height=45.dp) {
          latestChange(reorderCardPlacement(currentPage,selected,true))
        }
        Btn("Send back",Modifier.width(128.dp),I.swapHorizontal,BtnKind.Secondary,
          height=45.dp) {
          latestChange(reorderCardPlacement(currentPage,selected,false))
        }
      }
    }
  }
}
