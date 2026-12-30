// A second pair of ears: prints what tinyasr hears in a 16 kHz mono 16-bit WAV file.
// ear <model.tzf> <vad.onnx> <context words> <file.wav>
#include "tinyasr.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t u32(const unsigned char *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

static unsigned char *read_file(const char *path, size_t *size) {
  FILE *f = fopen(path, "rb");
  if (!f) return NULL;
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  rewind(f);
  unsigned char *d = n > 0 && n < (64L << 20) ? malloc((size_t)n) : NULL;
  if (d && fread(d, 1, (size_t)n, f) != (size_t)n) { free(d); d = NULL; }
  fclose(f);
  *size = d ? (size_t)n : 0;
  return d;
}

// Prints the values of every "text" key.
static void print_texts(const char *json) {
  const char *p = json;
  while ((p = strstr(p, "\"text\":\"")) != NULL) {
    p += 8;
    while (*p && *p != '"') {
      if (*p == '\\' && p[1]) { p++; putchar(*p == 'n' || *p == 't' ? ' ' : *p); } else putchar(*p);
      p++;
    }
    putchar(' ');
  }
}

int main(int argc, char **argv) {
  if (argc != 5) { fputs("usage: ear model.tzf vad.onnx context file.wav\n", stderr); return 2; }
  char err[512] = "";
  size_t n;
  unsigned char *d = read_file(argv[4], &n);
  if (!d || n < 44 || memcmp(d, "RIFF", 4)) { fputs("not a WAV file\n", stderr); return 1; }
  size_t at = 12, size = 0;
  while (at + 8 <= n) {
    size = u32(d + at + 4);
    if (!memcmp(d + at, "data", 4)) break;
    at += 8 + size + size % 2;
  }
  if (at + 8 > n) { fputs("no sound in the file\n", stderr); return 1; }
  if (size > n - at - 8) size = n - at - 8;
  // Half a second of silence at the end lets the last word finish.
  size_t samples = size / 2, total = samples + 8000;
  float *x = calloc(total, sizeof *x);
  if (!x) return 1;
  for (size_t i = 0; i < samples; i++) x[i] = (int16_t)(d[at + 8 + 2 * i] | d[at + 9 + 2 * i] << 8) / 32768.f;

  tinyasr_models *m = tinyasr_load_file(argv[1], argv[2], err, sizeof err);
  if (!m) { fprintf(stderr, "%s\n", err); return 1; }
  tinyasr_set_threads(m, 6);
  tinyasr_file *t = tinyasr_file_new(m, "tr", 0, err, sizeof err);
  if (!t) { fprintf(stderr, "%s\n", err); return 1; }
  if (argv[3][0]) tinyasr_file_set_context(t, argv[3], NULL, NULL, 0);
  tinyasr_file_push(t, x, total);
  tinyasr_file_finish(t);
  const char *r;
  while ((r = tinyasr_file_next(t)) != NULL) print_texts(r);
  putchar('\n');
  tinyasr_file_free(t);
  return 0;
}
