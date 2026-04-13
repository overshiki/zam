let arr = ccall make_array 2 5 0 in
let _ = ccall array_set 3 arr 0 10 in
let _ = ccall array_set 3 arr 1 20 in
let _ = ccall array_set 3 arr 2 30 in
let x0 = ccall array_get 2 arr 0 in
let x1 = ccall array_get 2 arr 1 in
let x2 = ccall array_get 2 arr 2 in
let len = ccall array_length 1 arr in
x0 + x1 + x2 + len
