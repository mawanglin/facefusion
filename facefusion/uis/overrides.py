from typing import Any, Dict, Optional
from urllib.parse import urlparse

from gradio_client import utils as gradio_client_utils

from facefusion import ffmpeg_builder
from facefusion.ffmpeg import run_ffmpeg
from facefusion.filesystem import get_file_size
from facefusion.temp_helper import create_temp_directory, get_temp_file_path
from facefusion.uis.types import MockArgs


def convert_video_to_playable_mp4(video_path : str) -> str:
	video_file_size = get_file_size(video_path)
	max_file_size = 512 * 1024 * 1024

	create_temp_directory(video_path)
	temp_video_path = get_temp_file_path(video_path)
	commands = ffmpeg_builder.set_input(video_path)

	if video_file_size > max_file_size:
		commands.extend(ffmpeg_builder.set_video_duration(10))

	commands.extend(ffmpeg_builder.force_output(temp_video_path))

	process = run_ffmpeg(commands)
	process.communicate()

	if process.returncode == 0:
		return temp_video_path

	return video_path


def add_relative_root_url(data : Any, root_url : str, previous_root_url : Optional[str]) -> Any:
	root_path = urlparse(root_url).path.rstrip('/') if root_url else ''

	def _add_root_url(file_dict : Dict[str, Any]) -> Dict[str, Any]:
		url = file_dict.get('url')
		if not isinstance(url, str):
			return file_dict
		if previous_root_url and url.startswith(previous_root_url):
			url = url[len(previous_root_url):]
		elif gradio_client_utils.is_http_url_like(url):
			return file_dict
		if root_path and not url.startswith(root_path + '/'):
			file_dict['url'] = root_path + url
		else:
			file_dict['url'] = url
		return file_dict

	return gradio_client_utils.traverse(data, _add_root_url, gradio_client_utils.is_file_obj_with_url)


def mock(*args : MockArgs, **kwargs : MockArgs) -> None:
	pass
