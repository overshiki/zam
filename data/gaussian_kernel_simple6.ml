let rec sum_array arr idx size acc =
  if idx >= size then acc
  else
    let x = ccall array_get 2 arr idx in
    let x_int = ccall int_of_float 1 x in
    sum_array arr (idx + 1) size (acc + x_int)
in

let arr = ccall make_array 2 3 (ccall float_of_int 1 0) in
let _ = ccall array_set 3 arr 0 (ccall float_of_int 1 1) in
let _ = ccall array_set 3 arr 1 (ccall float_of_int 1 0) in
let _ = ccall array_set 3 arr 2 (ccall float_of_int 1 0) in
sum_array arr 0 3 0
