let arr = ccall make_array 2 3 (ccall float_of_int 1 0) in
let _ = ccall array_set 3 arr 1 42 in
ccall array_get 2 arr 1
