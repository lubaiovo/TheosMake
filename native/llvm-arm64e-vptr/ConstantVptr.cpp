// A constant-initialized vptr must use the same key-2 schema that virtual-call
// loads authenticate. Explicit dynamic construction is a separate control.
struct Base { virtual int value(); };
int Base::value() { return 17; }
struct Child : Base { int value() override; };
int Child::value() { return 31; }
struct Other { virtual int other(); };
int Other::other() { return 43; }
struct Multiple : Base, Other {
  int value() override;
  int other() override;
};
int Multiple::value() { return 47; }
int Multiple::other() { return 53; }
struct Nested { Base base; Child child; };

Base global_base;
Child global_child;
Multiple global_multiple;
Base global_array[2];
Nested global_nested;

int call_base(Base *p) { return p->value(); }
int call_other(Other *p) { return p->other(); }
using Member = int (Base::*)();
Member global_member = &Base::value;
int call_member(Base *p) { return (p->*global_member)(); }

struct Runtime {
  Runtime();
  virtual int value();
  int field;
};
Runtime::Runtime() : field(61) {}
int Runtime::value() { return field; }
Runtime global_runtime;
int call_runtime(Runtime *p) { return p->value(); }

