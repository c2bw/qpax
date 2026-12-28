// Offline QIF adapter for trusted fixtures only.
#include <nghttp3/nghttp3.h>
#include <assert.h>
#include <endian.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void record(FILE *out, uint64_t id, nghttp3_buf *a, nghttp3_buf *b) {
  uint64_t key = htobe64(id);
  uint32_t len = htobe32(nghttp3_buf_len(a) + (b ? nghttp3_buf_len(b) : 0));
  if (!len) return;
  fwrite(&key,8,1,out);
  fwrite(&len,4,1,out);
  fwrite(a->pos,1,nghttp3_buf_len(a),out);
  if (b) fwrite(b->pos,1,nghttp3_buf_len(b),out);
}
static void field(nghttp3_rcbuf *s, int sep) {
  nghttp3_vec v = nghttp3_rcbuf_get_buf(s);
  fwrite(v.base,1,v.len,stdout);
  putchar(sep);
  nghttp3_rcbuf_decref(s);
}
int main(int argc, char **argv) {
  assert(argc==7 || argc==8);
  const nghttp3_mem *mem=nghttp3_mem_default();
  size_t cap=atoi(argv[2]), budget=atoi(argv[3]);
  FILE *in=fopen(argv[5],"rb"), *out=fopen(argv[6],"wb");
  assert(in && out);
  if (!strcmp(argv[1],"encode")) {
    nghttp3_qpack_encoder *e;
    assert(!nghttp3_qpack_encoder_new(&e,cap,mem));
    nghttp3_qpack_encoder_set_max_dtable_capacity(e,cap);
    nghttp3_qpack_encoder_set_max_blocked_streams(e,budget);
    nghttp3_nv list[4096];
    size_t n=0,id=0;
    char line[65536];
    while (fgets(line,sizeof(line),in)) {
      if (*line=='#') continue;
      line[strcspn(line,"\n")]=0;
      if (*line) {
        char *key=strdup(line), *val=strchr(key,'\t');
        assert(val && n<4096);
        *val++=0;
        list[n++]=(nghttp3_nv){(uint8_t*)key,(uint8_t*)val,strlen(key),strlen(val),0};
      } else if (n) {
        nghttp3_buf p={0},r={0},c={0};
        id+=4;
        assert(!nghttp3_qpack_encoder_encode(e,&p,&r,&c,id,list,n));
        record(out,0,&c,NULL);
        record(out,id,&p,&r);
        if (atoi(argv[4])) nghttp3_qpack_encoder_ack_everything(e);
        nghttp3_buf_free(&p,mem);
        nghttp3_buf_free(&r,mem);
        nghttp3_buf_free(&c,mem);
        while(n) free((void*)list[--n].name);
      }
    }
    if (argc==8) {
      FILE *feedback=fopen(argv[7],"rb");
      assert(feedback);
      uint8_t bytes[4096];
      size_t count;
      while ((count=fread(bytes,1,sizeof(bytes),feedback))) {
        assert(nghttp3_qpack_encoder_read_decoder(e,bytes,count)==count);
      }
      assert(!nghttp3_qpack_encoder_get_num_blocked_streams2(e));
      fclose(feedback);
    }
    nghttp3_qpack_encoder_del(e);
  } else {
    nghttp3_qpack_decoder *d;
    assert(!nghttp3_qpack_decoder_new(&d,cap,budget,mem));
    uint64_t id;
    while(fread(&id,8,1,in)) {
      uint32_t len;
      assert(fread(&len,4,1,in));
      len=be32toh(len);
      id=be64toh(id);
      uint8_t *data=malloc(len);
      assert(fread(data,1,len,in)==len);
      if (!id) assert(nghttp3_qpack_decoder_read_encoder(d,data,len)==len);
      else {
        nghttp3_qpack_stream_context *ctx;
        assert(!nghttp3_qpack_stream_context_new(&ctx,id,mem));
        uint8_t flags;
        size_t pos=0;
        do {
          nghttp3_qpack_nv nv;
          nghttp3_ssize used=nghttp3_qpack_decoder_read_request(d,ctx,&nv,&flags,data+pos,len-pos,1);
          assert(used>=0 && !(flags & NGHTTP3_QPACK_DECODE_FLAG_BLOCKED));
          pos+=used;
          if(flags & NGHTTP3_QPACK_DECODE_FLAG_EMIT) {
            field(nv.name,'\t');
            field(nv.value,'\n');
          }
        } while(!(flags & NGHTTP3_QPACK_DECODE_FLAG_FINAL));
        assert(pos==len);
        putchar('\n');
        nghttp3_qpack_stream_context_del(ctx);
      }
      free(data);
      uint8_t feedback[65536];
      nghttp3_buf buf={feedback,feedback+sizeof(feedback),feedback,feedback};
      assert(nghttp3_qpack_decoder_get_decoder_streamlen2(d)<=sizeof(feedback));
      nghttp3_qpack_decoder_write_decoder(d,&buf);
      record(out,id,&buf,NULL);
    }
    nghttp3_qpack_decoder_del(d);
  }
  fclose(out);
  fclose(in);
}
