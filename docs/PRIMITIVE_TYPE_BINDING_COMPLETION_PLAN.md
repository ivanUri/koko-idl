# Koko-IDL — Primitive Type System & Executable Binding Completion Plan

**Ngày đánh giá:** 2026-12-18  
**Repository:** [ivanUri/koko-idl](https://github.com/ivanUri/koko-idl)  
**Baseline source:** `36ad7d1bd9f1549cfe75367bc5de04227b33c070` (main)  
**Toolchain:** Zig 0.17.1  
**Trạng thái:** IMPLEMENTED / VERIFIED for standalone batches A-E; V8/koko-core integration remains a separate blocked Batch F gate.

## 10. Execution checkpoint — Batch A (2026-12-18)

Batch A is implemented in this batch commit and verified against the standalone
Zig test suite on Zig 0.17.1. `ir.Kind.bigint` is now canonical, compiler
builtin dependency collection treats `bigint` as a builtin, and contract
codegen emits an arbitrary-precision sign/magnitude BigInt contract plus exact
multi-limb constants. DOMString/USVString contracts use UTF-16 code units while
ByteString remains octets. Executable codegen preserves scalar width/sign names
and emits exact descriptors for all supported typed-array and BufferSource
categories; host identity/lifetime capabilities remain explicit.

This checkpoint does not claim the executable ABI is complete: nullable,
optional/default, variadic, reverse conversion, ownership and overload
selection remain Batch B–D work. The test suite was run with the repository's
Zig 0.17.1 toolchain; external V8/koko-core integration remains out of scope.

## 1. Mục tiêu và phạm vi

Hoàn thiện end-to-end các kiểu nguyên thủy WebIDL và các kiểu scalar/built-in cơ bản, từ parser, semantic, canonical IR, contract codegen, executable binding đến adapter. Tận dụng thuật toán hiện tại trong `src/conversion.zig`, `src/strings.zig`, `src/runtime.zig` và `src/composite.zig`; không viết lại compiler hoặc tạo conversion engine thứ hai.

Phạm vi P0 trong tài liệu này là **ưu tiên engineering của primitive/binding**, không thay đổi tên package hoặc mẫu số P0/P1/P2 của conformance ledger. Không tự động đánh dấu toàn bộ WebIDL đã conformant khi bài toán scalar hoàn thành. Không mở rộng đại trà Dictionary, Sequence, Union, Promise, DOM hoặc Web API cho đến khi primitive contracts đủ ổn định. Các kiểu phức hợp chỉ dùng để kiểm tra tích hợp/regression cần thiết.

Tham chiếu chuẩn: [WHATWG Web IDL](https://webidl.spec.whatwg.org/), đặc biệt IDL types, JavaScript type mapping, integer conversions, floating-point conversions, extended attributes, effective overload set. Khi tạo test, ưu tiên phiên bản chuẩn đã pin trong repo để tái lập kết quả; ghi rõ nếu có khác biệt với living standard. [WebIDL2.js](https://github.com/w3c/webidl2.js), [Web Platform Tests](https://github.com/web-platform-tests/wpt).

## 2. Baseline và nguồn bằng chứng

- `src/parser.zig`: nhận dạng primitive spelling, nullable/optional/variadic; không đồng nghĩa với semantic hoặc runtime hoàn chỉnh.
- `src/semantic.zig`: builtin classification, literal/default, type extended attributes, distinguishability.
- `src/ir.zig`: `Kind`, `Type`, `Parameter`, `kindOf`, `lowerTypeResolved`.
- `src/conversion.zig`: `IntegerTarget`, `FloatingTarget`, `NumericTarget`, `NumericValue`, `TypeMappingTarget`, `mapValue`, `numericToJs`, BigInt storage và ownership.
- `src/strings.zig`: ba kiểu string, UTF-16/UTF-8/WTF-8, string policy và reverse mapping.
- `src/runtime.zig`: engine-neutral value kinds, capabilities, ownership và cleanup.
- `src/binding.zig`: executable ABI với `ConversionKind`, `NativeValue`, `Parameter`, `Host`, dispatch.
- `src/binding_codegen.zig`: executable wrapper generator; khác backend `src/codegen.zig` sinh contract.
- `src/compiler.zig`: multi-file symbol/dependency graph; `src/root.zig`: public module API.

Các liên kết dưới đây pin theo baseline: [IR](https://github.com/ivanUri/koko-idl/blob/36ad7d1bd9f1549cfe75367bc5de04227b33c070/src/ir.zig#L8-L65), [conversion](https://github.com/ivanUri/koko-idl/blob/36ad7d1bd9f1549cfe75367bc5de04227b33c070/src/conversion.zig#L742-L981), [strings](https://github.com/ivanUri/koko-idl/blob/36ad7d1bd9f1549cfe75367bc5de04227b33c070/src/strings.zig), [binding ABI](https://github.com/ivanUri/koko-idl/blob/36ad7d1bd9f1549cfe75367bc5de04227b33c070/src/binding.zig), [binding codegen](https://github.com/ivanUri/koko-idl/blob/36ad7d1bd9f1549cfe75367bc5de04227b33c070/src/binding_codegen.zig#L60-L111), [contract codegen](https://github.com/ivanUri/koko-idl/blob/36ad7d1bd9f1549cfe75367bc5de04227b33c070/src/codegen.zig#L368-L424).

### 2.1. Ma trận 14 primitive chính thức

Ký hiệu: PRESENT = thấy triển khai trực tiếp trong source nhưng không khẳng định conformance; WRONG_MAP = mất ngữ nghĩa trong ABI; MISSING = thiếu mapping riêng. Parser/semantic nhận dạng toàn bộ 14 kiểu; conversion có đường thuật toán/capability cho toàn bộ 14; IR có 13 kind riêng; executable ABI chỉ có 2/14 kiểu nguyên thủy được biểu diễn riêng đúng loại cơ bản (boolean và long). Các số này không phải % pass test.

| WebIDL | Native | Parser/semantic | Conversion | Canonical IR | Executable binding ABI |
|---|---|---|---|---|---|
| boolean | bool | PRESENT | PRESENT | PRESENT | PRESENT |
| byte | i8 | PRESENT | PRESENT | PRESENT | WRONG_MAP → long |
| octet | u8 | PRESENT | PRESENT | PRESENT | WRONG_MAP → long |
| short | i16 | PRESENT | PRESENT | PRESENT | WRONG_MAP → long |
| unsigned short | u16 | PRESENT | PRESENT | PRESENT | WRONG_MAP → long |
| long | i32 | PRESENT | PRESENT | PRESENT | PRESENT |
| unsigned long | u32 | PRESENT | PRESENT | PRESENT | MISSING |
| long long | i64 | PRESENT | PRESENT | PRESENT | MISSING |
| unsigned long long | u64 | PRESENT | PRESENT | PRESENT | MISSING |
| float | f32, restricted | PRESENT | PRESENT | PRESENT | MISSING |
| unrestricted float | f32, unrestricted | PRESENT | PRESENT | PRESENT | MISSING |
| double | f64, restricted | PRESENT | PRESENT | PRESENT | MISSING |
| unrestricted double | f64, unrestricted | PRESENT | PRESENT | PRESENT | MISSING |
| bigint | owned arbitrary-precision magnitude | PRESENT | PRESENT | MISSING (named fallback) | WRONG_MAP possibility (named → object) |

### 2.2. Kiểu scalar cơ bản ngoài 14 primitive

| Kiểu | Hiện trạng conversion | Hiện trạng IR | Việc còn thiếu trong binding |
|---|---|---|---|
| DOMString | UTF-16 + policy | PRESENT | Bảo toàn UTF-16, quy ước encoding/lifetime rõ ràng |
| USVString | surrogate normalization | PRESENT | Đảm bảo normalize hai chiều |
| ByteString | kiểm tra 0..255, widen on output | PRESENT | ABI hiện ánh xạ sang DOMString; cần kind riêng |
| any | borrowed pass-through | PRESENT | Pass-through không coercion, giữ identity |
| symbol | opaque host value | PRESENT | ValueKind/kind riêng; không nhầm object/string |
| object | adapter/capability | PRESENT | Kiểm chứng chính xác JS object conversion theo chuẩn pin; không tự ý boxing nếu không được spec yêu cầu |
| undefined | host sentinel capability | PRESENT | Phân biệt undefined value với void return |
| nullable T? | runtime/composite policy | PRESENT | ABI hiện reject nullable |
| omitted / optional / default | metadata ở IR, partial host handling | PRESENT | Descriptor và dispatch đúng ba trạng thái, không làm mất default |
| null | JS value/nullable state, không phải primitive WebIDL riêng | không cần primitive kind riêng | Phân biệt với undefined và omitted |

Typed arrays, ArrayBuffer, DataView, SharedArrayBuffer và BufferSource **không thuộc 14 primitive**. Chỉ xử lý guard chống mapping sai ở P0, giữ backlog tích hợp riêng.

## 3. Phát hiện lỗi và sửa bắt buộc

### PRIM-01 — BigInt bị phân loại sai xuyên pipeline (P0)
**Bằng chứng:** semantic nhận `bigint` là builtin; `ir.Kind` và `kindOf` thiếu bigint. `lowerTypeResolved` trả về `.named`; contract codegen `validateType` kiểm tra named phải được định nghĩa trong module; executable codegen ánh xạ named sang object. `compiler.zig` builtin dependency list cũng thiếu bigint.
- Bổ sung first-class bigint trong canonical IR, type lowering, validation, stable IDs và serialization.
- Đồng bộ xử lý name/dependency builtin với semantic (không tạo dependency tới type definition giả bigint).
- Sinh Zig contract với biểu diễn arbitrary precision phù hợp, dựa trên kiểu đã có; không dùng i64, u64 hay f64 thay thế.
- Xử lý constant/default bigint dưới dạng integer literal chính xác, không mất những bit ngoài 64-bit; chỉ chấp nhận dạng được spec pin cho phép.
- Kiểm tra mọi exhaustive switch, type interop, manifests, alias, nullable, return/parameter/attribute, source spans, diagnostics.
- Test: `interface Values { bigint echo(bigint value); };` phải parse/validate/lower/generate/compile và chạy với bigint nhiều limb; round-trip âm/dương/zero, allocation failure, unsupported host capability. Test codegen trước fix phải tái hiện sai phân loại hoặc lỗi; không tạo type giả để tránh lỗi.

### PRIM-02 — Mất width/sign/policy khi sinh binding (P0)
**Bằng chứng:** `binding_codegen.conversionKind` nhóm byte/octet/short/unsigned short/long thành long. `binding.NativeValue` hiện chỉ có long i32.
- Mỗi số nguyên có descriptor giữ đúng target/width/sign; dùng `conversion.integer` / `numericValue...` và reverse `numericToJs`, không sao chép thuật toán.
- Giữ nguyên 3 mode modulo/clamp/enforce_range từ type/member/typedef metadata đã resolve theo quy tắc semantic.
- Các kiểu chưa hỗ trợ phải fail closed bằng UnsupportedBindingType và diagnostic, không sinh wrapper sai loại.
- Regression với các giá trị phân biệt: byte(255) = -1, octet(300) = 44, short(65535) = -1, unsigned short(-1) = 65535, unsigned long(-1) = 4294967295 (default modulo); octet Clamp(300) = 255; octet EnforceRange(300) → TypeError.
- Tất cả 8 targets × 3 modes, biên min/max, âm/dương, zero/negative zero, NaN/Infinity, ties-to-even, fractions, JS safe integer boundary và giá trị lớn; dùng independent oracle/reference vectors, tránh tính expected từ code cần test.

### PRIM-03 — Float/unrestricted/BigInt chưa đi qua ABI (P0)
- Bổ sung f32/f64, phân biệt restricted/unrestricted trong descriptor; tận dụng floating normalization có sẵn.
- Restricted reject non-finite (kể cả overflow khi narrow f32); unrestricted preserve Infinity/NaN/negative zero theo chuẩn; rounding, subnormal, underflow, signed zero.
- BigInt dùng ToBigInt riêng; reject Number khi spec yêu cầu; numeric Number conversions không silently narrow BigInt. Không chuyển ToNumber qua BigInt hoặc gọi user coercion nhiều lần.
- Hỗ trợ hai chiều JS→native và native→JS, capability missing phải rõ ràng; kiểm chứng error/ownership.

### PRIM-04 — DOMString/USVString/ByteString bị làm mất ngữ nghĩa (P0)
**Bằng chứng:** `binding_codegen` gộp ByteString với DOMString, `NativeValue` chỉ có `[]const u8`; contract codegen cũng biểu diễn ba loại bằng cùng kiểu bytes.
- Ba kind/descriptor riêng; tận dụng `strings.StringValue`, UTF-16, normalization, reverse mapping và WTF-8/UTF-8 existing.
- Không coi ByteString là UTF-8. ByteString kiểm tra code units >255 → TypeError; output widen từng octet.
- DOMString giữ isolated surrogates; USVString thay isolated surrogate bằng U+FFFD; valid pairs giữ đúng scalar.
- Nếu ABI yêu cầu bytes, quy ước encoding/ownership tường minh: DOMString cần lossless UTF-16 hoặc WTF-8 tại boundary, USVString có thể UTF-8, ByteString octets. Không chuyển tất cả thành lossy UTF-8.
- Áp dụng LegacyNullToEmptyString đúng vị trí theo chuẩn pin, kiểm tra default/nullable trước coercion theo đúng thứ tự.
- Test embedded NUL, empty, ASCII, Latin-1, non-BMP, surrogate đơn/cặp sai, ByteString U+0100, emoji, ToString throws/reentrant, reverse conversion, cleanup khi lỗi.

### PRIM-05 — Any, symbol, undefined và object semantics (P0)
- Runtime.ValueKind hiện có bigint/symbol nhưng binding.ValueKind thiếu chúng. Dùng canonical discriminant/shared descriptor hoặc cross-walk lossless; không tạo danh sách không đồng bộ.
- any giữ original value identity, không tự ToString/ToNumber/boxing; symbol giữ identity, reject invalid type đúng chuẩn (không nhầm Symbol với object); undefined sentinel phân biệt void return.
- Review object conversion theo chính xác bản WebIDL đã pin; hiện conversion có ToObject capability. Kiểm chứng primitive, null, undefined, object và function bằng spec độc lập; chỉ boxing nếu thuật toán thực sự yêu cầu, không suy từ tên capability.
- Native return/argument conversion phải giữ exception identity; không tạo TypeError mới thay pending JS exception. Đảm bảo borrowed/promoted/owned lifetime đúng.
- Interface named có brand riêng: không coerce arbitrary named/interface/dictionary/enum/callback thành object. Chỉ cho phép opaque host path khi mô hình rõ ràng, có kiểm chứng; nếu không thì fail closed.

### PRIM-06 — Nullable/optional/default + argument count (P0)
**Bằng chứng:** `binding.Parameter` chỉ name/kind/optional; `binding_codegen` reject nullable/variadic; `convertArguments` reject đối số thừa; `selectMethod` lọc max arity.
- Bảo toàn `nullable`, `optional`, `default_value`, `variadic`, resolved type policy từ IR sang executable descriptors. Không dùng một optional pointer để gộp null, omitted, explicit undefined.
- Tuân thủ chuẩn về omitted/undefined/default, conversion order, too few arguments và extra arguments (không ném TypeError chỉ vì có dư đối số cho fixed-arity thông thường; thực hiện arity theo effective overload set).
- Default được kiểm tra trên kiểu đã resolve và áp dụng trước coercion khi chuẩn yêu cầu. Không ép missing argument thành string "undefined" hoặc number 0 nếu có default.
- Variadic: hỗ trợ đầy đủ hoặc explicit UnsupportedBindingType; không tính là PASS khi chỉ support parser/IR.
- Regression constructor/method/getter/setter, zero/one/many, explicit undefined vs omitted vs null vs provided, default scalar/string/bigint, optional-with-default, extra argument có observable coercion (không chạm tới đối số bị bỏ qua).

### PRIM-07 — Overload resolution chưa đầy đủ (P0/P1)
**Bằng chứng:** executable `selectMethod` chỉ resolve required/optional arity. Semantic/IR đã có một phần distinguishability và effective overload metadata.
- Dùng một mô hình effective overload set/thông tin distinguishability chung; bổ sung phần thiếu theo spec pin, không viết một algorithm mâu thuẫn với semantic.
- Chọn overload trước observable conversion; không thử coercion nhánh A rồi fallback sang B. Xác minh brand/receiver trước các side effects khi spec yêu cầu.
- Regression overload cùng arity giữa long/DOMString, boolean, nullable, symbol, numeric/bigint nếu hợp lệ theo spec pin, optional/default/variadic, constructor/operation.
- Với overload không hỗ trợ, fail closed có diagnostic; không quảng bá complete overload conformance chỉ từ arity.
- Phần union/dictionary overload nâng cao được theo dõi riêng nếu chưa nằm trong scalar slice; không làm mất existing behavior.

### PRIM-08 — Chặn mapping sai typed arrays/BufferSource (P0 guard; tích hợp đầy đủ P1+)
- Canonical executable codegen now distinguishes Uint8Array, Int8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array, Float16Array, Float32Array, Float64Array, BigInt64Array, BigUint64Array, ArrayBuffer, SharedArrayBuffer, DataView, ArrayBufferView and BufferSource.
- The ABI validates element width, byte range, detached/shared/resizable policy and exact category before reverse conversion. Host `isTypedArray` and `isBufferSource` capabilities are required for returned engine values; no typed array silently falls back to `Uint8Array` or `object`.
- The generated binding regression covers all typed-array names, BufferSource metadata and malformed explicit null/return cases. TextEncoder compatibility remains covered by the existing consumer gates.
- Real-engine detached/shared/resizable ownership, byte offsets and V8 handle lifetime remain migration work; this checkpoint does not claim engine conformance.

## 4. Định hướng kiến trúc

Giữ dependency một chiều: source → lexer/parser/AST → semantic → canonical IR → contract/executable codegen → engine-neutral binding/conversion/runtime → host adapter. V8, Node.js và koko-core không được import vào compiler core.

Đề xuất hình thành một canonical vocabulary dùng chung cho primitive kinds và conversion policy. Chọn vị trí/module phù hợp dựa trên dependency graph, không bắt buộc file mới hay big-bang rewrite; có thể giữ IR và runtime types khác nhau nếu cross-walk exhaustive, lossless và có một source of truth. Không thêm enum trùng lặp thiếu test.

Descriptor tham khảo (không phải API cố định):

```zig
pub const TypeDescriptor = struct {
    kind: TypeKind,
    nullable: bool = false,
    numeric_policy: NumericPolicy = .modulo,
    string_policy: StringPolicy = .normal,
};
```

Tách type identity khỏi parameter semantics (optional, variadic, default), giữ type annotation trên nested/alias types. Đánh giá tương thích ABI và public Zig package; nếu thay đổi shape, migrate callers có kiểm soát hoặc version ABI, không âm thầm làm gãy Koko Core. Giữ source span, deterministic IDs, output ordering, lỗi rõ ràng. Dùng descriptor/capability hiện có nếu phù hợp hơn.

Ownership: xác định rõ borrowed host handle, owned native string/bigint, allocator và owner context, return lifetime, exactly-once cleanup ở mọi đường success/error. Test allocation failure và native callback throws. Không tự giữ handle qua call scope nếu chưa promote đúng.

## 5. Lộ trình triển khai theo vertical slices

Thứ tự đề xuất; tuân thủ `AGENTS.md` và `conformance/workflow.py next/status`. Nếu có prerequisite chưa hoàn thành, xử lý trước hoặc checkpoint rõ ràng thay vì bypass dependency.

| Batch | Phạm vi | Exit gate |
|---|---|---|
| A | PRIM-01; fail-closed guards PRIM-02/04/08 | BigInt IR/contract đúng; invalid mappings không còn silently accepted; regression đỏ trước/sau xanh |
| B | PRIM-02 và PRIM-03, 14 primitive | ABI descriptors, forward/reverse conversion đủ 8 integer + 4 float + bool + bigint; generated fixture compile/execute |
| C | PRIM-04 và PRIM-05 | Chuỗi/any/symbol/object/undefined, exception identity, lifetime; independent reverse/forward vectors |
| D | PRIM-06 và scalar PRIM-07 | Optional/default/nullable/extra args/overload scalar; unsupported shapes fail closed |
| E | Regression, deterministic output, standalone validation và CI | Native unit/CLI/codegen/fuzz/stability gates; ledger và docs trung thực |
| F | Tích hợp thực tế có kiểm soát (separate koko-core work) | Pin core/IDL commits, production TextEncoder regression, representative API mỗi nhóm, V8 behavior, Chromium differential/WPT; rollback plan |

Không mở rộng hàng loạt Web API hoặc sinh thêm inventory chỉ để tăng số row. Không tạo một hệ thống runtime mới.

## 6. Kế hoạch test và tiêu chí nghiệm thu

1. **Table-driven spec tests:** 14 primitive, 3 string, các basic value kinds, JS→native/native→JS với expected độc lập. Test cả error cases.
2. **Pipeline fixtures:** parser, semantic, IR JSON, C/host-neutral Zig contract nếu hiện có, executable wrapper. Generate hai lần byte-identical; compile và execute tất cả 14 primitive + scalar types được support. Kiểm tra typedef/alias, nullable, extended attributes, default, return, getter/setter/constructor.
3. **ABI safety:** native result sai kind, unsupported capability, borrowed/owned/cleanup, conversion callback gọi đúng một lần, cleanup khi allocation fail, pending exception identity, reentrant hooks, argument excess không coerced.
4. **Regression:** calculator, web-platform, web-platform-full, binding overload/ownership, TextEncoder fixture (standalone; core runtime test tách riêng). Không sửa expected chỉ để test pass.
5. **Fuzz/determinism:** preserve existing fuzz targets, thêm malformed scalar annotation/default và numeric boundary cases khi phù hợp; kiểm chứng stable IDs, source spans và compiler diagnostics.
6. **Verification matrix:** Zig 0.17.1; Debug, ReleaseSafe, ReleaseFast, ReleaseSmall, Linux/Windows/macOS host coverage nếu có; cross-compile không được gọi là native execution. Tránh claim pass nếu Zig không có.
7. **Real-engine gate:** một adapter đại diện thực thi JavaScript thật; kiểm chứng behavior, descriptor, receiver brand, defaults, Unicode, typed array guards, lifetime và exception identity. Dùng reference pinned Chromium/WebIDL2/WPT (WebIDL2 chủ yếu grammar/AST, không dùng như oracle conversion runtime). Nếu không có engine/corpus, đánh dấu BLOCKED và giữ command/evidence; không thay thế bằng mock rồi claim real-engine PASS.
8. **Acceptance:** mọi 14 primitive được phân loại lossless ở IR và ABI, forward/reverse mapping có independent executable evidence; ba string đúng encoding, basic value mapping rõ ràng, unsupported shapes fail closed, no known silent mis-mapping. Các policy/overload chưa thực hiện phải có trạng thái riêng, không tính vào scope DONE.

Các lệnh tham khảo (đọc AGENTS và actual build/workflow trước khi chạy):
```sh
zig version
python3 conformance/workflow.py next
python3 conformance/workflow.py status
zig build fmt
zig build
zig build test
zig build test -Doptimize=ReleaseSafe
zig build test -Doptimize=ReleaseFast
zig build test -Doptimize=ReleaseSmall
zig build run -- check examples/calculator.idl
zig build run -- check examples/web-platform-full.idl
zig build run -- dump-ir --json examples/web-platform.idl
python3 conformance/test_conversion_reference.py
python3 conformance/test_binding_codegen.py
python3 conformance/workflow.py validate
python3 conformance/workflow.py test
python3 conformance/p1/workflow_p1.py validate
python3 conformance/p1/workflow_p1.py test
```
Chạy cả các gate string/IR/codegen/runtime/stability phù hợp có thật trong repo, và test mới cho primitive. Dùng workflow checkpoint theo package thực tế, ghi tested SHA, toolchain, môi trường, command, exit code, evidence digest và test cases. Standalone không build koko-core theo AGENTS.md.

## 7. Conformance, CI và tài liệu

Baseline:
- P0 697 PASS / 724, 27 UNTESTED; xem actual ledger và không nâng status bằng symbol presence.
- P1 36 VERIFIED trên 48 mục, 3 NOT_APPLICABLE, 6 BLOCKED, 2 PARTIAL, 1 MISSING; kiểm tra báo cáo mới trước chỉnh sửa.
- P2 6.439 records: 6.324 IMPLEMENTED, 83 VERIFIED, 31 MISSING, 1 PARTIAL. Đây là inventory hỗn hợp không phải số primitive/API còn thiếu; 83 VERIFIED gồm 66 metadata checks và 17 migration evidence.
- [Zig CI baseline](https://github.com/ivanUri/koko-idl/actions/runs/50270591783) success; [Conformance CI](https://github.com/ivanUri/koko-idl/actions/runs/50270591716) failure: log ghi PASS rows reference unavailable commits; workflow dùng checkout mặc định. Điều tra shallow clone, provenance và commit tồn tại (ví dụ checkout fetch-depth: 0 nếu phù hợp), không vô hiệu hóa verification gate. Log cũng có dòng failed command cần điều tra riêng, không quy toàn bộ lỗi chỉ về checkout.
- P2 source lock baseline đánh dấu koko-idl/koko-core dirty; nhiều external source unavailable. Tái lập audit từ clean pinned checkouts; không nâng VERIFIED khi chỉ source scan hoặc metadata regeneration pass. P2 workflow cần gate có môi trường/checkout phù hợp, không bắt standalone core compiler phụ thuộc runtime.
- Core TextEncoder pilot (checkpoint core 7cfaf6e0) báo cáo 953/953 pass, 124 skipped; Core metadata 1040 binding và 66 manual-review metadata PASS. Đó là evidence có scope, không phải independent verification của toàn bộ primitive ABI.

Giữ `docs/IMPLEMENTATION_STATUS.md`, `docs/REMAINING_WORK.md`, API/architecture nếu cần, conformance maps/progress/checkpoints/report và test-evidence nhất quán với thay đổi; không sửa inventory counts để che lỗi. Ghi rõ baseline commit, commit mới, status từng PRIM và các bloque chưa giải quyết. Chỉ mark DONE khi đủ reviewed scope + independent tests + reproducible evidence. Tài liệu này là implementation plan; không phải bằng chứng đã thực hiện.

## Standalone continuation checkpoint - 2026-12-19

The implementation remains scoped to the runtime-neutral IDL compiler and
executable binding ABI. Generated `maplike.get` now carries an additive
`TypeDescriptor.allows_undefined` bit so a missing key is not conflated with a
stored nullable value. Setlike entry validation can use the host's optional
`keyedCollectionSameValueZero` capability instead of treating opaque handle
addresses as JavaScript equality.

PRIM-01 through PRIM-08 remain `VERIFIED` for the standalone scope already
documented in this plan. The 724-row conformance denominator is unchanged.
The generated binding gate passes on Zig 0.17.1. Native coverage-guided fuzzing
is `BLOCKED` on Windows by the Zig 0.17.1 COFF/Windows fuzzing limitation; this
is recorded as an environment blocker, not a project PASS or FAIL.

## Batch B–D execution checkpoint (2026-12-18)

Batch A is recorded by commit `765e03d`; Batch B by `ddd780f`; Batch C by
`85301db`; and Batch D by `2c3ba42`. The standalone executable slice now has
one canonical owned BigInt type shared by `conversion.zig` and `binding.zig`,
exact native kinds for all 14 primitive types, descriptor-carried numeric and
string policies, distinct string storage, explicit value identity kinds,
nullable/optional/default/omitted/variadic states, and scalar overload
selection before conversion.

Historical Batch B-D evidence on Zig 0.17.1: root tests `405/405` with
`-fno-fuzz`, binding ABI tests `9/9`, binding-codegen tests `6/6`, and
`conformance/test_binding_codegen.py` generated, compiled and executed both a
calculator wrapper and an all-14-primitive wrapper. The previous 724-row
conformance denominator is unchanged. V8, WPT differential execution,
BufferSource integration and koko-core migration remain Batch F blockers and
are not claimed here.

The ABI migration contract is additive for descriptor-aware hosts:
`convertDescriptor`, `convertDefaultDescriptor`, and `toJsDescriptor` are
optional; existing `convert`, `convertDefault`, and `toJs` callbacks remain
valid. New generated bindings use exact string payload fields (`dom_string`,
`usv_string`, `byte_string`) and `binding.BigInt`; the old generic string
payload is no longer accepted, so hosts must migrate to the lossless fields.

## Batch E execution checkpoint (2026-12-18)

Batch E is recorded by commits `327cb8d`, `5e4eeb6` and `0179ca1`. The
executable generator now emits exact typed-array/BufferSource descriptors,
static/special/constant/namespace dispatch, and host-callback operation
descriptors for maplike, setlike and iterable members. Generated calculator,
all-14-primitive, declaration and maplike fixtures compile and execute native
callbacks through the standalone ABI. Collection object materialization,
iterator protocol behavior and real-engine brand/lifetime checks remain host or
Batch F responsibilities.

Current standalone evidence is root `412/412`, binding ABI `11/11`,
binding-codegen `9/9`, and `conformance/test_binding_codegen.py` PASS on Zig
0.17.1. The 724-row denominator and all external blockers are unchanged.

## 8. Không làm

- Không viết lại conversion algorithms đã đúng, không tạo engine mới hoặc import V8/koko-core vào compiler.
- Không dùng fake PASS, source presence, mock-only tests hoặc metadata-only checks để gọi là runtime conformant.
- Không copy/relicense code từ koko-core nếu chưa review provenance/licensing; tuân thủ AGPL-3.0-only của core và trạng thái giấy phép của IDL.
- Không thay đổi các module ngoài scope, không làm mất ownership ABI hoặc thay đổi public API vô cớ.
- Không merge code khi có regression chưa giải thích; không force-push main hay ghi đè thay đổi đồng thời.

## 9. Definition of Done cho primitive slice

- [ ] 14/14 primitive có IR kind & canonical mapping lossless.
- [ ] 14/14 primitive có executable binding descriptors & forward/reverse conversion.
- [ ] Integer/float policies, BigInt exactness và scalar edge cases kiểm chứng.
- [ ] DOMString, USVString, ByteString có encoding/ownership contract đúng.
- [ ] any, symbol, undefined, object, nullable/optional/default hoạt động ở scope đã chấp nhận.
- [ ] Extra arguments và scalar overloads đúng spec; variadic/nested unsupported có diagnostic nếu ngoài scope chưa hoàn thành.
- [ ] Không còn silent mapping ByteString→DOMString, small integer→long, arbitrary named→object hoặc arbitrary typed_array→Uint8Array.
- [ ] Generated code deterministic, compilable và thực thi tests; regression toàn bộ standalone suite được ghi nhận.
- [ ] Checkpoint, mapping, test evidence, docs cập nhật theo actual commit.
- [ ] Core/V8 pilot và external differential gate có evidence hoặc được ghi rõ BLOCKED; không tuyên bố production readiness nếu vẫn blocked.

**Result cần bàn giao:** commit(s) nhỏ theo batch, danh sách files changed, bảng PRIM-01..08 và trạng thái, test commands/results, known blockers, ABI compatibility note và bước tiếp theo. Người triển khai phải đọc tài liệu này cùng AGENTS.md trên main mới nhất, không triển khai từ một snapshot cũ nếu code đã thay đổi.
