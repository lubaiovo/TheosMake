extern int may_throw(int);
int catching(int x) {
  try { return may_throw(x) + 1; }
  catch (...) { return (x ^ 3) - 7; }
}
__attribute__((noinline)) int dynamic_stack(int x) {
  volatile char data[(x & 15) + 1];
  data[0] = (char)x;
  if (x > 8) return data[0] + 1;
  return data[0] - 1;
}
__attribute__((annotate("nofla nobcf nosub"), noinline))
int disabled(int x, int y) {
  if (x > y) return x + y;
  return x - y;
}
__attribute__((annotate("fla bcf sub"), noinline))
int annotation_only(int x, int y) {
  if (x > y) return (x + y) ^ 7;
  return (x - y) | 3;
}
