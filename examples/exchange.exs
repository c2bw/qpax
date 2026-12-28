# Each tuple of states lives on opposite ends of one direction.
# A transport must deliver every returned control binary once in order.
import Qpax
settings = [capacity: 256, blocked: 1]
{:ok, cap, e} = capacity(encoder(settings), 256)
d = decoder(settings)
headers = [{":method", "GET"}, {":authority", "example.org"}, {"authorization", "secret", :never}]
{:ok, wire, insert, e} = encode(e, 4, headers)
{:blocked, d} = decode(d, 4, wire)
{:ok, [{4, ^headers}], ack, d} = feed_encoder(d, cap <> insert)
{:ok, e} = feed_decoder(e, ack)
trailers = [{"x-result", "ok"}]
{:ok, end_section, "", e} = encode(e, 4, trailers)
{:ok, ^trailers, "", d} = decode(d, 4, end_section)
{:ok, wire, insert, e} = encode(e, 8, [{":authority", "other.example"}])
{:blocked, d} = decode(d, 8, wire)
{cancel, d} = cancel(d, 8)
{:ok, e} = feed_decoder(e, cancel)
{:ok, [], inc, _d} = feed_encoder(d, insert)
{:ok, _e} = feed_decoder(e, inc)
# The response direction has separate settings and independent tables.
{:ok, response, "", _} = encode(encoder(), 4, [{":status", "200"}])
{:ok, [{":status", "200"}], "", _} = decode(decoder(), 4, response)
