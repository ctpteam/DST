library(duckdb)
library(DBI)
library(dplyr)
library(arrow)

# Function definition
view_parquet <- function(path, action = c("head", "str")) {
  # Ensure the action argument is valid
  action <- match.arg(action)
  
  # Debugging: Print the provided path
  cat("Provided Path:", path, "\n")
  
  # Check if the path is a directory or a file
  if (dir.exists(path)) {
    # List all Parquet files in the directory
    parquet_files <- list.files(path, pattern = "\\.parquet$", full.names = TRUE)
    
    if (length(parquet_files) == 0) {
      stop("No Parquet files found in the specified directory.")
    }
    
    # Read the first Parquet file to get schema information or head
    df <- read_parquet(parquet_files[1])
  } else if (file.exists(path)) {
    # Read the Parquet file
    df <- read_parquet(path)
  } else {
    stop("The specified path does not exist.")
  }
  
  # Connect to an in-memory DuckDB database
  con <- dbConnect(duckdb::duckdb(), ":memory:")
  
  # Register the data frame as a table in DuckDB
  dbWriteTable(con, "parquet_data", df)
  
  # Perform action based on the argument
  result <- NULL
  if (action == "head") {
    result <- tbl(con, "parquet_data") %>%
      head(6) %>%
      collect()
  } else if (action == "str") {
    # Use glimpse to print a detailed structure summary
    glimpse(df)
  }
  
  # Disconnect from the database
  dbDisconnect(con)
  
  return(result)
}

# Example usage:
# Using forward slashes
view_parquet("Z:/Workdata/703740/rawdata_parquet_ctp/grunddata/medication/lmdb200812.parquet", action = "str")

# Using properly escaped backslashes
view_parquet("Z:/Workdata/703740/rawdata_parquet_ctp/grunddata/medication/lmdb200812.parquet/part_000000.parquet", action = "head")

