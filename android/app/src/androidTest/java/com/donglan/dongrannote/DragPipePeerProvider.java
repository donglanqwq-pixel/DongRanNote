package com.donglan.dongrannote;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileNotFoundException;

/** Test fixture only. Exposes the peer's generated media and round-trip note. */
public final class DragPipePeerProvider extends ContentProvider {
    static final String MIME = "application/vnd.lightweightnotes.document";
    static final String NOTE = "round-trip.dlnote";
    static final String IMAGE = "drag-test.png";
    static final String PDF = "drag-test.pdf";
    static final String UNSUPPORTED = "unsupported.zip";

    static Uri uri(String name) {
        return new Uri.Builder().scheme("content")
                .authority("com.donglan.dongrannote.test.drop-fixture")
                .appendPath(name).build();
    }

    @Override public boolean onCreate() { return true; }
    @Override public String getType(Uri uri) {
        if (uri(NOTE).equals(uri)) return MIME;
        if (uri(IMAGE).equals(uri)) return "image/png";
        if (uri(PDF).equals(uri)) return "application/pdf";
        if (uri(UNSUPPORTED).equals(uri)) return "application/zip";
        return null;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (getType(uri) == null || !"r".equals(mode) || getContext() == null) {
            throw new FileNotFoundException();
        }
        return ParcelFileDescriptor.open(new File(getContext().getCacheDir(), uri.getLastPathSegment()),
                ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] args, String sort) {
        if (getType(uri) == null || getContext() == null) return null;
        String name = uri.getLastPathSegment();
        String[] columns = projection == null
                ? new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE}
                : projection;
        MatrixCursor cursor = new MatrixCursor(columns);
        MatrixCursor.RowBuilder row = cursor.newRow();
        for (String c : columns) {
            if (OpenableColumns.DISPLAY_NAME.equals(c)) row.add(name);
            else if (OpenableColumns.SIZE.equals(c)) row.add(new File(getContext().getCacheDir(), name).length());
            else row.add(null);
        }
        return cursor;
    }

    @Override public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException(); }
    @Override public int delete(Uri uri, String selection, String[] args) { throw new UnsupportedOperationException(); }
    @Override public int update(Uri uri, ContentValues values, String selection, String[] args) { throw new UnsupportedOperationException(); }
}
