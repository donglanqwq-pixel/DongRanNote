import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:lightweight_notes/core/ink.dart';
import 'package:lightweight_notes/core/models.dart';
import 'package:lightweight_notes/data/export_service.dart';
import 'package:lightweight_notes/data/library_repository.dart';
import 'package:lightweight_notes/data/media_service.dart';
import 'package:pdfrx/pdfrx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('v4 iPad reference: graphite point to face, rectangular marker and ink wash',() async {
    final objects=<NoteObject>[];
    void mark(BrushKind kind, int color, double width, double x,double y,double span,double amplitude,double cycles,double tilt,{bool ramp=false}) {
      final brush=BrushPreset(kind:kind,width:width,color:color);
      final pts=<InkPoint>[];
      for(var i=0;i<=120;i++){
        final t=i/120, phase=t*cycles*math.pi*2;
        final p=kind==BrushKind.brush && tilt<.2 ? .13+.76*math.pow((math.cos(phase)+1)/2,2):.72;
        pts.add(InkPoint(x+t*span,y+amplitude*math.sin(phase),pressure:p.toDouble(),time:i*7,
          tilt:ramp?t*tilt:tilt,orientation:-.10));
      }
      objects.add(createInkStroke(pts,brush));
    }
    const blue=0xff247aa3, yellow=0xffffb900,black=0xff151419;
    mark(BrushKind.highlighter,yellow,14,30,86,210,32,1.2,.08);
    mark(BrushKind.highlighter,yellow,14,290,82,366,38,1.35,1.42);
    mark(BrushKind.pencil,blue,4.5,30,180,210,13,2.5,.06);
    mark(BrushKind.pencil,blue,4.5,290,180,366,13,3.3,1.4);
    mark(BrushKind.pencil,blue,4.5,36,235,610,12,4,1.4,ramp:true);
    mark(BrushKind.brush,black,6,36,304,610,20,2.6,.05);
    mark(BrushKind.brush,black,6,42,408,602,25,2.5,1.38);
    final note=Notebook(id:'reference-v4',title:'试写',pages:[NotePage(id:'p',width:700,height:480,objects:objects)]);
    final repo=await LibraryRepository.open(store:MemoryKeyValueStore());
    final media=MediaService(repo);final service=ExportService(media);
    final dir=await Directory('build/reference-v4').create(recursive:true);
    final png=(await service.export(note,const ExportOptions(format:ExportFormat.png,scale:1))).bytes;
    await File('${dir.path}/sample.png').writeAsBytes(png);
    final bitmap=img.decodePng(png)!;
    // Contrast inside an upright/side graphite line (identical ink and pressure).
    double strongest(int x, int y,int r) {
      var max=0.0;
      for(var j=y-r;j<=y+r;j++){max=math.max(max,(255-bitmap.getPixel(x,j).r).toDouble());}
      return max;
    }
    double contrast(int start,int span,double cycles){
      double sum=0;
      for(var x=start+8;x<start+span-8;x++) {
        final y=(180+13*math.sin((x-start)/span*cycles*2*math.pi)).round();
        sum+=strongest(x,y,3);
      }
      return sum/(span-16);
    }
    final point=contrast(30,210,2.5),face=contrast(290,366,3.3);
    print('graphite local peak red-channel contrast: point=$point face=$face');
    expect(point,greaterThan(face*1.35));
    final b=BrushPreset(kind:BrushKind.pencil,width:4.5);
    final upright=inkPointWidth(const InkPoint(0,0,tilt:0),null,b);
    expect(inkPointWidth(const InkPoint(0,0,tilt:1.4),null,b),greaterThan(9*upright));
    Pdfrx.cacheDirectoryPath=Directory('build/test_pdf_cache').absolute.path;
    Pdfrx.pdfiumModulePath=File('build/native_assets/windows/pdfium.dll').absolute.path;
    await media.initializePdf();
    final pdf=(await service.export(note,const ExportOptions(format:ExportFormat.pdf))).bytes;
    final doc=await PdfDocument.openData(pdf);
    try {
      final raster=(await doc.pages.single.render(width:700,height:480,fullWidth:700,fullHeight:480))!;
      try {
        final reopened=img.Image.fromBytes(width:700,height:480,bytes:raster.pixels.buffer,bytesOffset:raster.pixels.offsetInBytes,numChannels:4,order:img.ChannelOrder.bgra);
        await File('${dir.path}/pdf.png').writeAsBytes(img.encodePng(reopened));
        for(final band in [const ui.Rect.fromLTRB(25,18,681,146),const ui.Rect.fromLTRB(25,154,680,260),const ui.Rect.fromLTRB(25,265,680,475)]){
          var diff=0.0,n=0;
          for (var y = band.top.toInt(); y < band.bottom; y++) {
            for (var x = band.left.toInt(); x < band.right; x++) {
              final a = bitmap.getPixel(x, y), b = reopened.getPixel(x, y);
              if (a.r < 225 || a.b < 225 || b.r < 225 || b.b < 225) {
                n++;
                diff += ((a.r-b.r).abs()+(a.g-b.g).abs()+(a.b-b.b).abs())/3;
              }
            }
          }
          expect(n,greaterThan(100));print('occupied-pixel PNG/PDF delta y=${band.top}: ${diff/n}');
          expect(diff/n,lessThan(30));
        }
      }finally{raster.dispose();}
    }finally{await doc.dispose();media.dispose();}
  });
}
