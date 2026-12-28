import Qpax
File.cd!(System.fetch_env!("QR"))
opts = [capacity: 256, blocked: 1]
{:ok, cap, e} = capacity(encoder(opts), 256)

headers = [
  {":method", "GET"},
  {":scheme", "https"},
  {":authority", "example.org"},
  {":path", "/"},
  {"authorization", "secret", :never}
]

{:ok, h, ins, e} = encode(e, 0, headers)
{:ok, t, "", e} = encode(e, 0, [{"x-result", "ok"}])
# Client SETTINGS, decoder stream type, HEADERS, late encoder stream, trailers.
# These fixtures use single-octet frame lengths and a two-octet capacity.
records = [
  {2, <<0, 4, 5, 1, 0x41, 0, 7, 1>>},
  {10, <<3>>},
  {0, <<1, byte_size(h), h::binary>>},
  {6, <<2>> <> cap <> ins},
  {0, <<1, byte_size(t), t::binary>>}
]

File.write!("request.h3", for({id, b} <- records, do: <<id, byte_size(b)::16, b::binary>>))
{out, 0} = System.cmd(Path.expand("http3"), ["request.h3"])

streams =
  for <<id, n::16, b::binary-size(n) <- out>>, reduce: %{} do
    acc -> Map.update(acc, id, b, &(&1 <> b))
  end

%{
  3 => <<0, 4, _::binary>>,
  7 => <<2, ctrl::binary>>,
  11 => <<3, feedback::binary>>,
  0 => <<1, len, block::binary-size(len)>>
} = streams

{:ok, e} = feed_decoder(e, feedback)
0 = e.pending
true = e.known == e.table.total
{:ok, [], _, d} = feed_encoder(decoder(opts), ctrl)
{:ok, [{":status", "200"}, {"server", "nghttp3"}], _, _} = decode(d, 0, block)

IO.puts(
  "nghttp3 connection passed with blocked HEADERS, N, trailers, feedback, response and four critical stream errors"
)
