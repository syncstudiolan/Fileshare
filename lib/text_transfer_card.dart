import 'app_top_notice.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'file_share_text.dart';

class TextTransferCard extends StatefulWidget {
  const TextTransferCard({super.key,required this.readMessage,
    required this.onDelete,required this.incoming,
    required this.source,required this.created,required this.wrap,this.status});
  final Future<File> Function() readMessage;
  final Future<void> Function() onDelete;
  final bool incoming;
  final String source;
  final Widget Function(Widget content) wrap;
  final DateTime created;
  final Widget? status;
  @override State<TextTransferCard> createState()=>_TextTransferCardState();
}
class _TextTransferCardState extends State<TextTransferCard> {
  late final Future<String> _preview=_loadPreview();
  Future<String> _loadPreview()async=>
    FileShareText.preview(await widget.readMessage());
  Future<void> _copy()async{
    try{
      final message=await (await widget.readMessage()).readAsString();
      await Clipboard.setData(ClipboardData(text:message));
      if(mounted)FileShareTopNotice.show(context,'Text copied');
    }catch(e){
      if(mounted)FileShareTopNotice.show(context,'Copy failed: $e');
    }
  }
  Future<void> _view()async{
    try{
      final message=await (await widget.readMessage()).readAsString();
      if(!mounted)return;
      await showDialog<void>(context:context,builder:(dialog)=>AlertDialog(
        title:const Text('Text message'),
        content:SizedBox(width:550,child:SingleChildScrollView(
          child:SelectableText(message))),
        actions:[TextButton(onPressed:()=>Navigator.pop(dialog),
          child:const Text('Close'))]));
    }catch(e){
      if(mounted)FileShareTopNotice.show(context,'Could not open text: $e');
    }
  }
  @override Widget build(BuildContext context){
    final dark=Theme.of(context).brightness==Brightness.dark;
    final ink=widget.incoming?Colors.white:
      (dark?const Color(0xFFEAF9FC):const Color(0xFF0A3A47));
    final mutedInk=widget.incoming?Colors.white70:
      (dark?Colors.white70:const Color(0xFF3E6570));
    Widget action(String title,IconData icon,VoidCallback tap)=>
      TextButton.icon(
        onPressed:tap,
        style:TextButton.styleFrom(
          padding:const EdgeInsets.symmetric(horizontal:8,vertical:4),
          minimumSize:const Size(0,30),
          tapTargetSize:MaterialTapTargetSize.shrinkWrap,
          backgroundColor:Colors.transparent,
          foregroundColor:mutedInk,
          shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(12))),
        icon:Icon(icon,size:15),
        label:Text(title,style:const TextStyle(
          fontSize:11.5,fontWeight:FontWeight.w600)));
    return widget.wrap(DefaultTextStyle.merge(
      style:TextStyle(color:ink),
      child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text(widget.source,maxLines:1,
                overflow:TextOverflow.ellipsis,
                style:TextStyle(fontSize:11,fontWeight:FontWeight.w700,
                  color:mutedInk)),
              const SizedBox(height:4),
              FutureBuilder<String>(future:_preview,builder:(context,snapshot)=>
                snapshot.hasError?const Text('Text not available yet')
                :!snapshot.hasData?const LinearProgressIndicator()
                :SelectableText(
                    snapshot.data!,
                    onTap:_view,
                    style:TextStyle(fontSize:15.5,height:1.32,color:ink))),
              const SizedBox(height:6),
              Row(children:[
                action('Copy Text',Icons.copy_rounded,()=>unawaited(_copy())),
                const SizedBox(width:4),
                action('Delete Text',Icons.delete_outline_rounded,
                  ()=>unawaited(widget.onDelete())),
                const Spacer(),
                Text('${widget.created.toLocal().hour.toString().padLeft(2,'0')}:'
                     '${widget.created.toLocal().minute.toString().padLeft(2,'0')}',
                  style:TextStyle(fontSize:10.5,fontWeight:FontWeight.w600,
                    color:mutedInk)),
                if(widget.status!=null)...[
                  const SizedBox(width:4),widget.status!,
                ],
              ]),
            ])));
  }
}
