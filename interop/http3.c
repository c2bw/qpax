// Fixed HTTP/3 stream integration fixture, using nghttp3's connection API.
// Input and output use a one-byte stream ID and a network-order uint16 length.
#include <nghttp3/nghttp3.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static int seen;
static const char *names[] = {":method", ":scheme", ":authority", ":path",
                              "authorization", "x-result"};
static const char *values[] = {"GET", "https", "example.org", "/", "secret", "ok"};

static void equal(nghttp3_rcbuf *s, const char *expected) {
  nghttp3_vec v = nghttp3_rcbuf_get_buf(s);
  assert(v.len == strlen(expected) && !memcmp(v.base, expected, v.len));
}

static int header(nghttp3_conn *c, int64_t id, int32_t token,
                  nghttp3_rcbuf *key, nghttp3_rcbuf *value,
                  uint8_t flags, void *u, void *s) {
  assert(id == 0 && seen < 6);
  equal(key, names[seen]);
  equal(value, values[seen]);
  if (seen == 4) assert(flags & NGHTTP3_NV_FLAG_NEVER_INDEX);
  ++seen;
  return 0;
}

static nghttp3_conn *server(void) {
  nghttp3_conn *c;
  nghttp3_callbacks callbacks = {.recv_header=header,.recv_trailer=header};
  nghttp3_settings settings;
  nghttp3_settings_default(&settings);
  settings.qpack_max_dtable_capacity = 256;
  settings.qpack_blocked_streams = 1;
  assert(!nghttp3_conn_server_new(&c,&callbacks,&settings,NULL,NULL));
  nghttp3_conn_set_max_client_streams_bidi(c, 4);
  assert(!nghttp3_conn_bind_control_stream(c, 3));
  assert(!nghttp3_conn_bind_qpack_streams(c, 7, 11));
  return c;
}

static void critical_errors(void) {
  for (uint8_t type=2; type<=3; ++type) {
    nghttp3_conn *c=server();
    assert(nghttp3_conn_read_stream2(c,2,&type,1,0,0)>=0);
    assert(nghttp3_conn_read_stream2(c,6,&type,1,0,0)==NGHTTP3_ERR_H3_STREAM_CREATION_ERROR);
    nghttp3_conn_del(c);
    c=server();
    assert(nghttp3_conn_read_stream2(c,2,&type,1,0,0)>=0);
    assert(nghttp3_conn_read_stream2(c,2,NULL,0,1,0)==NGHTTP3_ERR_H3_CLOSED_CRITICAL_STREAM);
    nghttp3_conn_del(c);
  }
}

#define NV(k,v) {(const uint8_t*)k,(const uint8_t*)v,sizeof(k)-1,sizeof(v)-1,0}
int main(int argc, char **argv) {
  assert(argc==2);
  critical_errors();
  nghttp3_conn *c=server();
  FILE *in=fopen(argv[1],"rb");
  assert(in);
  int id, sections=0;
  while ((id=fgetc(in))!=EOF) {
    int hi=fgetc(in), lo=fgetc(in);
    assert(hi>=0 && lo>=0);
    int n=hi*256+lo;
    if (id==0) ++sections;
    for (int i=0;i<n;++i) {
      uint8_t b;
      assert(fread(&b,1,1,in)==1);
      int fin=id==0 && sections==2 && i+1==n;
      assert(nghttp3_conn_read_stream2(c,id,&b,1,fin,0)>=0);
    }
    if (id==0 && sections==1) assert(seen==0);
    if (id==6) assert(seen==5);
  }
  fclose(in);
  assert(seen==6);
  nghttp3_nv response[]={NV(":status","200"),NV("server","nghttp3")};
  assert(!nghttp3_conn_submit_response(c,0,response,2,NULL));
  for (;;) {
    int64_t stream;
    int fin;
    nghttp3_vec v[16];
    nghttp3_ssize count=nghttp3_conn_writev_stream(c,&stream,&fin,v,16);
    assert(count>=0);
    if (stream==-1) break;
    size_t written=0;
    for (int i=0;i<count;++i) {
      assert(v[i].len<=65535);
      putchar(stream);
      putchar(v[i].len>>8);
      putchar(v[i].len&255);
      fwrite(v[i].base,1,v[i].len,stdout);
      written+=v[i].len;
    }
    assert(!nghttp3_conn_add_write_offset(c,stream,written));
  }
  nghttp3_conn_del(c);
}
