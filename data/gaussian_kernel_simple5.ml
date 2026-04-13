let rec gaussian x =
  let x_float = ccall float_of_int 1 x in
  let neg_one = ccall float_of_int 1 (0 - 1) in
  let two = ccall float_of_int 1 2 in
  let x2 = x_float *. x_float in
  let neg_x2 = neg_one *. x2 in
  let neg_x2_div_2 = neg_x2 /. two in
  ccall exp 1 neg_x2_div_2
in

let rec apply_gaussian src dst idx size =
  if idx >= size then dst
  else
    let x = ccall array_get 2 src idx in
    let y = gaussian x in
    let _ = ccall array_set 3 dst idx y in
    apply_gaussian src dst (idx + 1) size
in

let src = ccall make_array 2 3 (ccall float_of_int 1 0) in
let _ = ccall array_set 3 src 0 0 in
let _ = ccall array_set 3 src 1 1 in
let _ = ccall array_set 3 src 2 2 in
let dst = ccall make_array 2 3 (ccall float_of_int 1 0) in
let _ = apply_gaussian src dst 0 3 in
let x0 = ccall int_of_float 1 (ccall array_get 2 dst 0) in
let x1 = ccall int_of_float 1 (ccall array_get 2 dst 1) in
let x2 = ccall int_of_float 1 (ccall array_get 2 dst 2) in
x0 + x1 + x2
