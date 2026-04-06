//! zamrun - Command-line interface

use std::env;
use std::path::Path;

use zamrun::{run_file, run_bytecode_traced, ZAMError};

fn print_usage() {
    eprintln!("zamrun - Rust ZAM Runtime v{}", zamrun::VERSION);
    eprintln!();
    eprintln!("Usage: zamrun [OPTIONS] <bytecode-file>");
    eprintln!();
    eprintln!("Options:");
    eprintln!("  -t, --trace     Enable execution tracing");
    eprintln!("  -h, --help      Show this help message");
    eprintln!("  -v, --version   Show version information");
    eprintln!();
    eprintln!("Examples:");
    eprintln!("  zamrun factorial.byt");
    eprintln!("  zamrun -t example1.byt");
}

fn main() {
    let args: Vec<String> = env::args().collect();
    
    if args.len() < 2 {
        print_usage();
        std::process::exit(1);
    }

    let mut trace = false;
    let mut file: Option<&str> = None;

    for arg in &args[1..] {
        match arg.as_str() {
            "-h" | "--help" => {
                print_usage();
                std::process::exit(0);
            }
            "-v" | "--version" => {
                println!("rzam {}", zamrun::VERSION);
                std::process::exit(0);
            }
            "-t" | "--trace" => {
                trace = true;
            }
            _ if arg.starts_with('-') => {
                eprintln!("Unknown option: {}", arg);
                print_usage();
                std::process::exit(1);
            }
            _ => {
                file = Some(arg);
            }
        }
    }

    let file = match file {
        Some(f) => f,
        None => {
            eprintln!("Error: No bytecode file specified");
            print_usage();
            std::process::exit(1);
        }
    };

    if !Path::new(file).exists() {
        eprintln!("Error: File not found: {}", file);
        std::process::exit(1);
    }

    let result = if trace {
        let code = zamrun::load_bytecode(file).expect("Failed to load bytecode");
        zamrun::run_bytecode_traced(&code)
    } else {
        run_file(file)
    };

    match result {
        Ok(value) => {
            println!("Result: {:?}", value);
        }
        Err(ZAMError::InvalidOpcode(op)) => {
            eprintln!("Error: Invalid opcode {}", op);
            std::process::exit(2);
        }
        Err(ZAMError::StepLimitExceeded(n)) => {
            eprintln!("Error: Step limit exceeded ({} steps)", n);
            std::process::exit(3);
        }
        Err(e) => {
            eprintln!("Error: {:?}", e);
            std::process::exit(1);
        }
    }
}
