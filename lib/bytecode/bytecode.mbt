///|
/// Constant pool entries in a compiled Proto.
#derive(Eq, @debug.Debug)
pub(all) enum ConstVal {
  Nil
  Bool(Bool)
  Int(Int64)
  Float(Double)
  Str(Bytes)
  /// List of consumed string keys for `TableRest` destructuring.
  KeyList(Array[Bytes])
}

///|
/// Upvalue capture descriptor.
#derive(Eq, @debug.Debug)
pub(all) struct UpvalDesc {
  /// True if captured from enclosing function's register stack; false if from enclosing upvalues.
  in_stack : Bool
  /// Register index (if `in_stack`) or enclosing upvalue index (if `!in_stack`).
  index : Int32
  /// Source name for diagnostics.
  name : String
}

///|
/// Register-based bytecode instructions for the Zua VM.
/// Using an algebraic enum keeps the ISA open-ended for future language features
/// (`match`, pipes, immutable collections, regexes) with no bitfield or 255-register ceiling.
#derive(Eq, @debug.Debug)
pub(all) enum Op {
  // Constants & moves
  LoadNil(Int32, Int32) // dst, count
  LoadBool(Int32, Bool) // dst, value
  LoadConst(Int32, Int32) // dst, const_idx
  LoadBuiltin(Int32, Int32) // dst, builtin_id (0=require,1=error,2=type,3=tostring,4=pcall,5=setmetatable)
  Move(Int32, Int32) // dst, src

  // Upvalues & closures
  GetUpval(Int32, Int32) // dst, upval_idx
  SetUpval(Int32, Int32) // upval_idx, src
  Closure(Int32, Int32) // dst, proto_idx
  CloseUpvals(Int32) // from_reg

  // Scope cleanup (`const close` and generic-for handles)
  MarkClose(Int32) // reg: register close handle (nil/false ignored; non-closable errors)
  CloseTo(Int32) // from_reg: close TBCs & open upvals >= base + from_reg with err=nil

  // Tables
  NewTable(Int32) // dst
  GetTable(Int32, Int32, Int32) // dst, tbl, key (respects __index)
  SetTable(Int32, Int32, Int32) // tbl, key, val (respects __newindex)
  RawSet(Int32, Int32, Int32) // tbl, key, val (bypasses metamethods)
  TablePush(Int32, Int32, Int32) // tbl, cursor_reg, val_reg: rawset tbl[cursor]=val; cursor+=1
  TableSpread(Int32, Int32, Int32) // tbl, cursor_reg, src_reg: copy raw entries shifted by cursor; cursor+=span(src)
  TableAppendMulti(Int32, Int32, Int32) // tbl, cursor_reg, first_reg: rawset multi results first_reg..multi_top at cursor++
  TableRest(Int32, Int32, Int32, Int32) // dst, src_reg, pos_count, consumed_const_idx

  // Binary operations
  Add(Int32, Int32, Int32)
  Sub(Int32, Int32, Int32)
  Mul(Int32, Int32, Int32)
  Div(Int32, Int32, Int32)
  IDiv(Int32, Int32, Int32)
  Mod(Int32, Int32, Int32)
  Pow(Int32, Int32, Int32)
  Concat(Int32, Int32, Int32)
  BAnd(Int32, Int32, Int32)
  BOr(Int32, Int32, Int32)
  BXor(Int32, Int32, Int32)
  Shl(Int32, Int32, Int32)
  Shr(Int32, Int32, Int32)

  // Unary operations
  Neg(Int32, Int32)
  BNot(Int32, Int32)
  Not(Int32, Int32)
  Len(Int32, Int32)

  // Comparisons (always produce Bool)
  Eq(Int32, Int32, Int32)
  Ne(Int32, Int32, Int32)
  Lt(Int32, Int32, Int32)
  Le(Int32, Int32, Int32)
  Gt(Int32, Int32, Int32)
  Ge(Int32, Int32, Int32)

  // Control flow (absolute PCs within Proto.code)
  Jump(Int32) // target_pc
  JumpIfFalse(Int32, Int32) // reg, target_pc
  JumpIfTrue(Int32, Int32) // reg, target_pc
  JumpIfNotNil(Int32, Int32) // reg, target_pc
  JumpIfNil(Int32, Int32) // reg, target_pc

  // Half-open numeric for loop `[start, stop)`
  // Slots: base=idx, base+1=stop, base+2=step, base+3=loop_var
  ForPrep(Int32, Int32) // base_reg, exit_pc
  ForLoop(Int32, Int32) // base_reg, body_pc

  // Calls, returns & multiple results
  Call(Int32, Int32, Bool, Int32, Int32) // func_reg, nfixed, last_is_multi, ret_reg, nresults (-1=MULTRET)
  TailCall(Int32, Int32, Bool) // func_reg, nfixed, last_is_multi
  CallNamed(Int32, Int32, Int32, Int32) // func_reg, args_tbl_reg, ret_reg, nresults (-1=MULTRET)
  TailCallNamed(Int32, Int32) // func_reg, args_tbl_reg
  Return(Int32, Int32, Bool) // first_reg, nfixed, last_is_multi
  SetMulti(Int32, Int32, Bool) // first_reg, nfixed, last_is_multi
  UnpackMulti(Int32, Int32, Int32) // dst_reg, src_multi_reg, count
}

///|
/// Builtin constant IDs matching LoadBuiltin.
pub const BUILTIN_REQUIRE : Int32 = 0

///|
pub const BUILTIN_ERROR : Int32 = 1

///|
pub const BUILTIN_TYPE : Int32 = 2

///|
pub const BUILTIN_TOSTRING : Int32 = 3

///|
pub const BUILTIN_PCALL : Int32 = 4

///|
pub const BUILTIN_SETMETATABLE : Int32 = 5

///|
/// Compiled function prototype.
#derive(@debug.Debug)
pub(all) struct Proto {
  source : String
  line_defined : Int32
  /// Retained parameter names for named-argument binding at runtime.
  param_names : Array[Bytes]
  has_rest : Bool
  max_regs : Int32
  code : Array[Op]
  /// 1-based source line per instruction (parallel with `code`).
  lines : Array[Int32]
  consts : Array[ConstVal]
  protos : Array[Proto]
  upvals : Array[UpvalDesc]
}

///|
/// Compile-time error with 1-based source line.
#derive(Eq, @debug.Debug)
pub(all) suberror CompileError {
  CompileError(Int32, String)
}
