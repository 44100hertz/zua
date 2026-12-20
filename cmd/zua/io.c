#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "moonbit.h"

static moonbit_bytes_t make_bytes_from_buf(const unsigned char *buf, size_t len) {
  moonbit_bytes_t out = moonbit_make_bytes_raw((int32_t)len);
  if (len > 0) {
    memcpy(out, buf, len);
  }
  return out;
}

static moonbit_bytes_t make_cstr_bytes(const char *s) {
  size_t len = strlen(s);
  return make_bytes_from_buf((const unsigned char *)s, len);
}

MOONBIT_FFI_EXPORT
void zua_write_stdout(moonbit_bytes_t data) {
  int32_t len = Moonbit_array_length(data);
  if (len > 0) {
    (void)fwrite(data, 1, (size_t)len, stdout);
  }
  fflush(stdout);
}

MOONBIT_FFI_EXPORT
void zua_write_stderr(moonbit_bytes_t data) {
  int32_t len = Moonbit_array_length(data);
  if (len > 0) {
    (void)fwrite(data, 1, (size_t)len, stderr);
  }
  fflush(stderr);
}

static moonbit_bytes_t read_stream(FILE *fp, int32_t *ok) {
  size_t cap = 4096;
  size_t len = 0;
  unsigned char *buf = (unsigned char *)malloc(cap);
  if (!buf) {
    *ok = 0;
    return make_cstr_bytes("out of memory");
  }
  for (;;) {
    if (len == cap) {
      size_t next_cap = cap * 2;
      unsigned char *next = (unsigned char *)realloc(buf, next_cap);
      if (!next) {
        free(buf);
        *ok = 0;
        return make_cstr_bytes("out of memory");
      }
      buf = next;
      cap = next_cap;
    }
    size_t n = fread(buf + len, 1, cap - len, fp);
    len += n;
    if (n == 0) {
      if (ferror(fp)) {
        int err = errno;
        free(buf);
        *ok = 0;
        return make_cstr_bytes(strerror(err));
      }
      break;
    }
  }
  moonbit_bytes_t result = make_bytes_from_buf(buf, len);
  free(buf);
  *ok = 1;
  return result;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t zua_read_stdin(int32_t *ok) {
  return read_stream(stdin, ok);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t zua_read_file(moonbit_bytes_t path_bytes, int32_t *ok) {
  int32_t plen = Moonbit_array_length(path_bytes);
  char *path = (char *)malloc((size_t)plen + 1);
  if (!path) {
    *ok = 0;
    return make_cstr_bytes("out of memory");
  }
  if (plen > 0) {
    memcpy(path, path_bytes, (size_t)plen);
  }
  path[plen] = '\0';

  FILE *fp = fopen(path, "rb");
  if (!fp) {
    int err = errno;
    free(path);
    *ok = 0;
    return make_cstr_bytes(strerror(err));
  }
  free(path);
  moonbit_bytes_t result = read_stream(fp, ok);
  fclose(fp);
  return result;
}
