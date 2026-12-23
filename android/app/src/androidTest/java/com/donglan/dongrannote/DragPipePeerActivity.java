package com.donglan.dongrannote;

import android.app.Activity;
import android.content.ClipData;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.pdf.PdfDocument;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.os.Process;
import android.os.ResultReceiver;
import android.util.Log;
import android.view.DragEvent;
import android.view.DragAndDropPermissions;
import android.view.Gravity;
import android.view.View;
import android.widget.TextView;
import java.io.ByteArrayOutputStream;
import java.io.ByteArrayInputStream;
import java.io.FileOutputStream;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.File;
import java.util.Arrays;
import java.util.zip.ZipEntry;
import java.util.zip.ZipInputStream;

/** A separate test-APK process and UID; do not rely on the target's class loader. */
public final class DragPipePeerActivity extends Activity {
    private static final String EDITOR_TEXT = "Drag Round Trip";

    @Override
    @SuppressWarnings("deprecation")
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        if ("com.donglan.dongrannote.test.RECEIVE_NOTE_DROP".equals(getIntent().getAction())) {
            showDropTarget();
            return;
        }
        if ("com.donglan.dongrannote.test.OFFER_EDITOR_DROP".equals(getIntent().getAction())) {
            showEditorDropPeer();
            return;
        }
        Uri uri = getIntent().getData();
        ResultReceiver reply = getIntent().getParcelableExtra("reply");
        if (uri == null || !"com.donglan.dongrannote.drag".equals(uri.getAuthority())
                || !"content".equals(uri.getScheme()) || reply == null) {
            finish();
            return;
        }
        new Thread(() -> read(uri, reply), "drag-pipe-peer").start();
    }

    private void showEditorDropPeer() {
        TextView target = new TextView(this);
        target.setGravity(Gravity.CENTER);
        try {
            Bitmap bitmap = Bitmap.createBitmap(180, 90, Bitmap.Config.ARGB_8888);
            bitmap.eraseColor(Color.rgb(44, 105, 195));
            try (FileOutputStream output = fixtureOutput(DragPipePeerProvider.IMAGE)) {
                if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)) {
                    throw new IOException("Cannot encode fixture image");
                }
            } finally { bitmap.recycle(); }
            PdfDocument pdf = new PdfDocument();
            try (FileOutputStream output = fixtureOutput(DragPipePeerProvider.PDF)) {
                PdfDocument.Page page = pdf.startPage(new PdfDocument.PageInfo.Builder(320, 480, 1).create());
                Paint paint = new Paint();
                paint.setColor(Color.rgb(205, 110, 40));
                page.getCanvas().drawRect(25, 25, 295, 90, paint);
                pdf.finishPage(page);
                pdf.writeTo(output);
            } finally { pdf.close(); }
            try (FileOutputStream output = fixtureOutput(DragPipePeerProvider.UNSUPPORTED)) {
                output.write(0);
            }
        } catch (IOException error) {
            Log.e("DlnoteDragFixture", "Could not create editor media fixture", error);
            finish();
            return;
        }
        target.setText("Hold and drag image, text and PDF to the editor");
        target.setOnLongClickListener(view -> {
            ClipData batch = new ClipData("Mixed editor test",
                    new String[] {"image/png", "application/zip", "text/plain", "application/pdf"},
                    new ClipData.Item(DragPipePeerProvider.uri(DragPipePeerProvider.IMAGE)));
            batch.addItem(new ClipData.Item(DragPipePeerProvider.uri(DragPipePeerProvider.UNSUPPORTED)));
            batch.addItem(new ClipData.Item(EDITOR_TEXT));
            batch.addItem(new ClipData.Item(DragPipePeerProvider.uri(DragPipePeerProvider.PDF)));
            return startGlobalDrag(view, batch);
        });
        target.setOnDragListener((view, event) -> {
            if (event.getAction() == DragEvent.ACTION_DRAG_STARTED) {
                return event.getLocalState() == null &&
                        (event.getClipDescription().hasMimeType("image/png")
                            || event.getClipDescription().hasMimeType("text/plain"));
            }
            if (event.getAction() != DragEvent.ACTION_DROP) return true;
            ClipData.Item item = event.getClipData().getItemAt(0);
            if (item.getUri() == null) {
                if (item.getText() == null || !EDITOR_TEXT.contentEquals(item.getText())) return false;
                Log.i("DlnoteDragFixture", "PASS editor drag: original text received");
                target.setText("Original text received");
                return true;
            }
            DragAndDropPermissions grant = requestDragAndDropPermissions(event);
            if (grant == null) return false;
            new Thread(() -> checkEditorImage(item.getUri(), grant, target), "media-drag-fixture").start();
            return true;
        });
        setContentView(target);
    }

    private FileOutputStream fixtureOutput(String name) throws IOException {
        return new FileOutputStream(new File(getCacheDir(), name));
    }

    private boolean startGlobalDrag(View view, ClipData data) {
        return view.startDragAndDrop(data, new View.DragShadowBuilder(view), this,
                View.DRAG_FLAG_GLOBAL | View.DRAG_FLAG_GLOBAL_URI_READ);
    }

    private void checkEditorImage(Uri uri, DragAndDropPermissions grant, TextView target) {
        try (InputStream image = getContentResolver().openInputStream(uri);
                InputStream original = new FileInputStream(new File(getCacheDir(), DragPipePeerProvider.IMAGE))) {
            if (image == null || !Arrays.equals(readFixture(image), readFixture(original))) {
                throw new IOException("Exported image is not the original");
            }
            Log.i("DlnoteDragFixture", "PASS editor drag: original image received");
            runOnUiThread(() -> target.setText("Original image received"));
        } catch (IOException | SecurityException error) {
            Log.e("DlnoteDragFixture", "Could not verify dropped editor image", error);
        } finally { grant.release(); }
    }

    private void showDropTarget() {
        TextView target = new TextView(this);
        target.setText("Note drag test target");
        target.setGravity(Gravity.CENTER);
        target.setOnDragListener((view, event) -> {
            switch (event.getAction()) {
                case DragEvent.ACTION_DRAG_STARTED:
                    return event.getLocalState() == null && event.getClipDescription().hasMimeType(DragPipePeerProvider.MIME);
                case DragEvent.ACTION_DROP:
                    DragAndDropPermissions grant = requestDragAndDropPermissions(event);
                    if (grant == null) return false;
                    Uri uri = event.getClipData().getItemAt(0).getUri();
                    new Thread(() -> openDroppedNote(uri, grant, target), "note-drag-fixture").start();
                    return true;
                default:
                    return true;
            }
        });
        setContentView(target);
    }

    private void openDroppedNote(Uri uri, DragAndDropPermissions grant, TextView target) {
        try {
            if (uri == null || !"com.donglan.dongrannote.drag".equals(uri.getAuthority())) {
                throw new IOException("Unexpected drag source");
            }
            boolean manifest = false, library = false, notebook = false;
            byte[] bytes;
            try (InputStream stream = getContentResolver().openInputStream(uri)) {
                if (stream == null) throw new IOException("Missing dropped file");
                bytes = readFixture(stream);
            }
            try (ZipInputStream archive = new ZipInputStream(new ByteArrayInputStream(bytes))) {
                ZipEntry entry;
                while ((entry = archive.getNextEntry()) != null) {
                    String name = entry.getName();
                    manifest |= "manifest.json".equals(name);
                    library |= "library.json".equals(name);
                    notebook |= name.startsWith("notebooks/") && name.endsWith(".json");
                }
            }
            if (!manifest || !library || !notebook) throw new IOException("Dropped file is not a note archive");
            try (FileOutputStream output = fixtureOutput(DragPipePeerProvider.NOTE)) {
                output.write(bytes);
            }
            Log.i("DlnoteDragFixture", "PASS native drag: received editable note under UID " + Process.myUid());
            runOnUiThread(() -> {
                target.setText("Received an editable note — drag it back");
                target.setOnLongClickListener(view -> {
                    ClipData data = new ClipData(DragPipePeerProvider.NOTE,
                            new String[] {DragPipePeerProvider.MIME},
                            new ClipData.Item(DragPipePeerProvider.uri(DragPipePeerProvider.NOTE)));
                    return startGlobalDrag(view, data);
                });
            });
        } catch (IOException | SecurityException error) {
            Log.e("DlnoteDragFixture", "Could not read the dropped note", error);
        } finally {
            grant.release();
        }
    }

    private byte[] readFixture(InputStream stream) throws IOException {
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        byte[] buffer = new byte[4096];
        int count;
        while ((count = stream.read(buffer)) != -1) {
            if (output.size() + count > 65536) throw new IOException("Test file is too large");
            output.write(buffer, 0, count);
        }
        return output.toByteArray();
    }

    private void read(Uri uri, ResultReceiver reply) {
        Bundle answer = new Bundle();
        answer.putInt("uid", Process.myUid());
        answer.putBoolean("granted", checkUriPermission(uri, Process.myPid(), Process.myUid(),
                Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED);
        try {
            ParcelFileDescriptor file = getContentResolver().openFileDescriptor(uri, "r");
            if (file == null) throw new IOException("Missing test descriptor");
            try (InputStream stream = new ParcelFileDescriptor.AutoCloseInputStream(file)) {
                answer.putByteArray("bytes", readFixture(stream));
            }
        } catch (IOException | SecurityException failure) {
            answer.putString("failure", failure.getClass().getSimpleName());
        }
        reply.send(0, answer);
        runOnUiThread(this::finish);
    }
}
