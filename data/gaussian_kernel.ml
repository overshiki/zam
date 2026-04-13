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

let rec apply_gaussian src dst idx size =
  if idx >= size then dst
  else
    let x = ccall array_get 2 src idx in
    let y = gaussian x in
    let _ = ccall array_set 3 dst idx y in
    apply_gaussian src dst (idx + 1) size
in

let rec sum_array arr idx size acc =
  if idx >= size then acc
  else
    let x = ccall array_get 2 arr idx in
    let x_int = ccall int_of_float 1 x in
    sum_array arr (idx + 1) size (acc + x_int)
in

let n = 5 in
let src = ccall make_array 2 (n + 1) (ccall float_of_int 1 0) in
let _ = fill_range src 0 (n + 1) in
let dst = ccall make_array 2 (n + 1) (ccall float_of_int 1 0) in
let _ = apply_gaussian src dst 0 (n + 1) in
sum_array dst 0 (n + 1) 0
