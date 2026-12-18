/* Recover an unfinalised AVAudioRecorder .m4a (no moov atom): walk the raw AAC
 * frames with a real decoder to find frame boundaries, and re-emit them as ADTS.
 * usage: recover_aac in.m4a data_offset out.aac   (AAC-LC, 48 kHz, mono) */
#include <neaacdec.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 4) { fprintf(stderr, "usage: %s in.m4a data_offset out.aac\n", argv[0]); return 2; }
    FILE *f = fopen(argv[1], "rb"); long start = atol(argv[2]); FILE *o = fopen(argv[3], "wb");
    if (!f || !o) { perror("open"); return 1; }
    fseek(f, 0, SEEK_END); long size = ftell(f); fseek(f, 0, SEEK_SET);
    unsigned char *buf = malloc(size);
    if (fread(buf, 1, size, f) != (size_t)size) { perror("read"); return 1; }

    NeAACDecHandle h = NeAACDecOpen();
    NeAACDecConfigurationPtr c = NeAACDecGetCurrentConfiguration(h);
    c->outputFormat = FAAD_FMT_16BIT; NeAACDecSetConfiguration(h, c);
    unsigned char asc[2] = {0x11, 0x88};           /* AAC-LC, 48 kHz, 1 channel */
    unsigned long sr; unsigned char ch;
    if (NeAACDecInit2(h, asc, 2, &sr, &ch) < 0) { fprintf(stderr, "decoder init failed\n"); return 1; }

    long pos = start, frames = 0, errors = 0, first_err = -1, maxlen = 0;
    while (pos < size - 1) {
        NeAACDecFrameInfo info;
        NeAACDecDecode(h, &info, buf + pos, size - pos);
        if (info.error || info.bytesconsumed == 0) {
            if (first_err < 0) first_err = pos;
            errors++; pos++;                        /* resync one byte at a time */
            continue;
        }
        long n = info.bytesconsumed, len = n + 7;
        unsigned char hd[7] = {0xFF, 0xF1, 0x4C,    /* MPEG-4 AAC-LC, 48 kHz */
            (unsigned char)(0x40 | (len >> 11)), (unsigned char)(len >> 3),
            (unsigned char)(((len & 7) << 5) | 0x1F), 0xFC};
        fwrite(hd, 1, 7, o); fwrite(buf + pos, 1, n, o);
        if (n > maxlen) maxlen = n;
        pos += n; frames++;
    }
    fclose(o);
    printf("frames %ld  (%.1f s = %.1f min)  errors %ld  first_error_at %ld  end_pos %ld of %ld  max_frame %ld bytes\n",
           frames, frames * 1024.0 / 48000, frames * 1024.0 / 48000 / 60, errors, first_err, pos, size, maxlen);
    return 0;
}
