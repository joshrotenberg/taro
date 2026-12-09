;; Naive doubly recursive Fibonacci: function call overhead and integer-valued arithmetic.
(fn fib [n]
  (if (< n 2)
      n
      (+ (fib (- n 1)) (fib (- n 2)))))

(print (string.format "fib(35) = %d" (fib 35)))
