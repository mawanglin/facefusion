from facefusion.types import Locales

LOCALES : Locales =\
{
	'en':
	{
		'help':
		{
			'model': 'choose the model responsible for enhancing the frame',
			'blend': 'blend the enhanced into the previous frame'
		},
		'uis':
		{
			'blend_slider': 'FRAME ENHANCER BLEND',
			'model_dropdown': 'FRAME ENHANCER MODEL'
		}
	},
	'zh_CN':
	{
		'help':
		{
			'model': '选择用于画面超分增强的模型',
			'blend': '将超分后的画面与原画面混合的比例'
		},
		'uis':
		{
			'blend_slider': '画质超分混合比例',
			'model_dropdown': '画质超分模型'
		}
	}
}
