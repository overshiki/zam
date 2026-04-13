let rec gaussian x =
  let x_float = ccall float_of_int 1 x in
  let neg_one = ccall float_of_int 1 (0 - 1) in
  let two = ccall float_of_int 1 2 in
  let x2 = x_float *. x_float in
  let neg_x2 = neg_one *. x2 in
  let neg_x2_div_2 = neg_x2 /. two in
  ccall exp 1 neg_x2_div_2
in

let rec fill_range arr idx size =
  if idx >= size then arr
  else
    let _ = ccall array_set 3 arr idx idx in
    fill_range arr (idx + 1) size
in

let arr = ccall make_array 2 3 (ccall float_of_int 1 0) in
let _ = fill_range arr 0 3 in
let x0 = ccall array_get 2 arr 0 in
let x1 = ccall array_get 2 arr 1 in
let x2 = ccall array_get 2 arr 2 in
x0 + x1 + x2
