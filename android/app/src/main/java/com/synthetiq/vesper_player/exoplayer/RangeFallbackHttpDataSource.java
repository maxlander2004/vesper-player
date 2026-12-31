package com.synthetiq.vesper_player.exoplayer;

import android.net.Uri;
import androidx.annotation.Nullable;
import androidx.media3.common.C;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.HttpDataSource;
import androidx.media3.datasource.TransferListener;
import java.io.EOFException;
import java.io.IOException;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Learns bounded-range loading only after a rejected GET succeeds with a valid HTTP 206. */
final class RangeFallbackHttpDataSource implements HttpDataSource {
    static final long CHUNK_SIZE = 1024 * 1024;
    private static final Pattern RANGE = Pattern.compile("bytes (\\d+)-(\\d+)/(\\d+)");
    private static final Map<String, Long> BOUNDED_URLS = new ConcurrentHashMap<>();
    private final HttpDataSource upstream;
    private DataSpec spec;
    private long position, remaining, chunkRemaining, totalLength;
    private boolean bounded, upstreamOpen;

    private RangeFallbackHttpDataSource(HttpDataSource upstream) { this.upstream = upstream; }

    static boolean requiresBoundedRanges(Uri uri) {
        return BOUNDED_URLS.containsKey(uri.toString());
    }

    @Override
    public long open(DataSpec dataSpec) throws HttpDataSourceException {
        spec = dataSpec;
        position = dataSpec.position;
        bounded = false;
        Long knownLength = BOUNDED_URLS.get(spec.uri.toString());
        if (spec.httpMethod == DataSpec.HTTP_METHOD_GET && knownLength != null
                && position < knownLength) {
            totalLength = knownLength;
            bounded = true;
            remaining = requestedRemaining();
            openChunk(Math.min(CHUNK_SIZE, remaining), false);
            return remaining;
        }
        upstreamOpen = true;
        try {
            return upstream.open(spec);
        } catch (InvalidResponseCodeException original) {
            // A 403 alone does not establish range support. Probe only a failed large GET.
            if (original.responseCode != 403 || spec.httpMethod != DataSpec.HTTP_METHOD_GET
                    || (spec.length != C.LENGTH_UNSET && spec.length <= CHUNK_SIZE)) throw original;
            try {
                closeUpstream();
                long probeLength = spec.length == C.LENGTH_UNSET
                        ? CHUNK_SIZE : Math.min(CHUNK_SIZE, spec.length);
                openChunk(probeLength, true);
                remaining = requestedRemaining();
                bounded = true;
                if (BOUNDED_URLS.size() >= 128) BOUNDED_URLS.clear();
                BOUNDED_URLS.put(spec.uri.toString(), totalLength);
                return remaining;
            } catch (HttpDataSourceException probeFailure) {
                try { closeUpstream(); } catch (HttpDataSourceException closeFailure) {
                    probeFailure.addSuppressed(closeFailure);
                }
                original.addSuppressed(probeFailure);
                throw original;
            }
        }
    }

    private long requestedRemaining() {
        long available = totalLength - position;
        return spec.length == C.LENGTH_UNSET ? available : Math.min(available, spec.length);
    }

    private void openChunk(long length, boolean learn) throws HttpDataSourceException {
        upstreamOpen = true;
        upstream.open(spec.buildUpon().setPosition(position).setLength(length).build());
        long[] range = responseRange();
        if (upstream.getResponseCode() != 206 || range == null || range[0] != position
                || range[2] <= position || range[1] < position || range[1] >= range[2]
                || range[1] - position != Math.min(length, range[2] - position) - 1
                || (!learn && range[2] != totalLength)) {
            BOUNDED_URLS.remove(spec.uri.toString());
            throw HttpDataSourceException.createForIOException(
                    new IOException("Server did not return the requested bounded range"),
                    spec, HttpDataSourceException.TYPE_OPEN);
        }
        totalLength = range[2];
        chunkRemaining = range[1] - range[0] + 1;
    }

    @Nullable
    private long[] responseRange() {
        for (Map.Entry<String, List<String>> header : upstream.getResponseHeaders().entrySet()) {
            if (header.getKey() == null || !header.getKey().equalsIgnoreCase("Content-Range")
                    || header.getValue().size() != 1) continue;
            Matcher match = RANGE.matcher(header.getValue().get(0).trim());
            if (!match.matches()) return null;
            try {
                return new long[]{Long.parseLong(match.group(1)), Long.parseLong(match.group(2)),
                        Long.parseLong(match.group(3))};
            } catch (NumberFormatException e) { return null; }
        }
        return null;
    }

    @Override
    public int read(byte[] buffer, int offset, int length) throws HttpDataSourceException {
        if (!bounded) return upstream.read(buffer, offset, length);
        if (length == 0) return 0;
        if (remaining == 0) return C.RESULT_END_OF_INPUT;
        if (chunkRemaining == 0) {
            closeUpstream();
            openChunk(Math.min(CHUNK_SIZE, remaining), false);
        }
        int read = upstream.read(buffer, offset, (int) Math.min(length, chunkRemaining));
        if (read == C.RESULT_END_OF_INPUT) {
            throw HttpDataSourceException.createForIOException(
                    new EOFException("Bounded response ended before the requested bytes"),
                    spec, HttpDataSourceException.TYPE_READ);
        }
        position += read;
        remaining -= read;
        chunkRemaining -= read;
        return read;
    }

    @Override public void addTransferListener(TransferListener listener) { upstream.addTransferListener(listener); }
    @Override public void setRequestProperty(String name, String value) { upstream.setRequestProperty(name, value); }
    @Override public void clearRequestProperty(String name) { upstream.clearRequestProperty(name); }
    @Override public void clearAllRequestProperties() { upstream.clearAllRequestProperties(); }
    @Nullable @Override public Uri getUri() { return upstream.getUri(); }
    @Override public int getResponseCode() { return upstream.getResponseCode(); }
    @Override public Map<String, List<String>> getResponseHeaders() { return upstream.getResponseHeaders(); }

    private void closeUpstream() throws HttpDataSourceException {
        if (upstreamOpen) { upstreamOpen = false; upstream.close(); }
    }
    @Override public void close() throws HttpDataSourceException { closeUpstream(); }

    static final class Factory implements HttpDataSource.Factory {
        private final HttpDataSource.Factory upstream;
        Factory(HttpDataSource.Factory upstream) { this.upstream = upstream; }
        @Override public HttpDataSource createDataSource() {
            return new RangeFallbackHttpDataSource(upstream.createDataSource());
        }
        @Override public Factory setDefaultRequestProperties(Map<String, String> headers) {
            upstream.setDefaultRequestProperties(headers);
            return this;
        }
    }
}